import { Suspense, lazy, useState, useEffect, useCallback, useMemo, useRef } from 'react';
import toast from 'react-hot-toast';
import { LibraryScreen } from './components/LibraryScreen';
import { FadedNotesScreen } from './components/FadedNotesScreen';
import { NoteEditorView } from './components/NoteEditorView';
import { AppModals } from './components/AppModals';
import { renderEntryScreen } from './components/entryScreens';
import { Auth as AuthScreen } from './components/entryScreenChunks';
import { renderAccountGate } from './components/accountGates';
import { BootBlankScreen, LoadingFallback } from './components/LoadingFallback';
import { LIBRARY_SEARCH_INPUT_ID, scheduleSearchFocus } from './utils/searchFocus';
import { withNotesFirst } from './utils/notesFirst';
import { clearScrollMemory, isPublicPageRoute, routeToDocumentTitle, routeToViewMode, useRouter } from './routing';
import { useAuth } from './contexts/AuthContext';
import { useEncryption } from './contexts/EncryptionContext';
import { createEncryptedNote } from './services/encryptedNotes';
import { useCardFocusReturn } from './hooks/useCardFocusReturn';
import { useNetworkStatus } from './hooks/useNetworkStatus';
import { useSchemaGuard } from './hooks/useSchemaGuard';
import { useNotesSync } from './hooks/useNotesSync';
import { useAppTheme } from './hooks/useAppTheme';
import { useAppNavigation } from './hooks/useAppNavigation';
import { useLibrarySearch } from './hooks/useLibrarySearch';
import { useAppShortcuts } from './hooks/useAppShortcuts';
import { useLibraryCardNavigation } from './hooks/useLibraryCardNavigation';
import { appBootScreen, useAppBoot } from './hooks/useAppLoader';
import { useEditorChunk } from './hooks/useEditorChunk';
import { useEditorWarmup } from './hooks/useEditorWarmup';
import { useShareRoute } from './hooks/useShareRoute';
import { useVisibleNoteSearch } from './hooks/useVisibleNotes';
import { useLibraryArrangement } from './hooks/useLibraryArrangement';
import { useSessionGuards } from './hooks/useSessionGuards';
import { useImport } from './hooks/useImport';
import { useDemoMigration } from './hooks/useDemoMigration';
import { useShareTargetNote } from './hooks/useShareTargetNote';
import { useNoteActions } from './hooks/useNoteActions';
import { useNewNoteRoute } from './hooks/useNewNoteRoute';
import { blocksWrites, isClientOutdated } from './services/schemaVersion';
import { holdsUnsavedDraft, useReleasedOpenNote, type OpenDraftState } from './hooks/useReleasedDraft';
import { useLockedNotes } from './hooks/useLockedNotes';
import { useFadedNotes } from './hooks/useFadedNotes';
import { useSyncActions } from './hooks/useSyncActions';
import { useTagActions } from './hooks/useTagActions';
import { useViewTransition } from './hooks/useViewTransition';
import { useInstallPrompt } from './hooks/useInstallPrompt';
import { useShareTarget } from './hooks/useShareTarget';
import { useSettingsModalState } from './hooks/useSettingsModalState';
import { heldSaves, useHeldSaves } from './stores/heldSaves';
import { useLockAfterSaving } from './hooks/useLockAfterSaving';
import { HeldSavesBoundary } from './components/HeldSavesBoundary';
import { SafeNoticeBoundary } from './components/SafeNoticeBoundary';
import './App.css';

interface AppProps {
  /**
   * The visitor came from the public shell (src/shells/PublicShell.tsx), which only
   * renders for a visitor with no session. The page they were on is already showing,
   * so the boot loader would only blank it for a moment before showing it again.
   */
  fromPublicShell?: boolean;
  /** Opened by Sign in or Start writing on the public shell, which cannot open it itself. */
  initialAuthModal?: 'login' | 'signup';
}

// The held-save notice is rare, so it is not in the app shell (issue #288). It is
// fetched when the vault opens, before any words can be held, and loaded with plain
// `lazy`: lazyWithRetry may reload the page, which would wipe held words.
const loadHeldSavesLayer = () => import('./components/HeldSavesLayer');
const HeldSavesLayer = lazy(loadHeldSavesLayer);
const loadAccountNotices = () => import('./components/accountNotices');
const ClientUpdateBanner = lazy(() => loadAccountNotices().then((m) => ({ default: m.ClientUpdateBanner })));
/** Notes in the library before the reminder shows: the two starter notes and three more. */
const RECOVERY_REMINDER_NOTES = 5;
const RecoveryKeyReminder = lazy(() => loadAccountNotices().then((m) => ({ default: m.RecoveryKeyReminder })));

function App({ fromPublicShell = false, initialAuthModal }: AppProps = {}) {
  const libraryFooterRef = useRef<HTMLElement>(null);
  const { user, loading: authLoading, isPasswordRecovery, clearPasswordRecovery, isDeparting, daysUntilRelease, isHydrating, lateDownloads, signOut, requestSignOut } = useAuth();
  const { keys, isEncryptionSetup, vaultStatus, isUnlocked, isRestoringKeys, lockVault, persistToLocal, recoveryScreen, setupScreen } = useEncryption();
  // Ref for encryption keys — used in realtime handlers to avoid stale closures
  // when the vault is locked/unlocked (avoids resubscribing Supabase channels)
  const keysRef = useRef(keys);
  keysRef.current = keys;
  const appLoadingMessage = 'Preparing your space...';

  // Network connectivity monitoring
  useNetworkStatus();

  // The migration level the database is at, read once the reader is signed in. The
  // result starts as `unknown`, which fails open: an offline reader must not be locked
  // out of their own notes because a version check could not reach the server.
  const {
    compatibility: schemaCompatibility,
    isChecking: isCheckingSchema,
    recheck: recheckSchema,
    clientVersion,
    isCheckingClientVersion,
    recheckClientVersion,
  } = useSchemaGuard(Boolean(user), user?.id);

  // View transitions for smooth navigation
  const { startTransition } = useViewTransition();

  // The URL is the single source of truth for where the app is. `view`, `isDemo`,
  // `notFound` and `selectedNoteId` are all read off it rather than kept beside it —
  // four states that could disagree with the address bar became one that cannot.
  const { route, navigate, replaceRoute } = useRouter({ allowPlayground: import.meta.env.DEV });
  const view = routeToViewMode(route);
  const isDemo = route.name === 'demo';

  const { navigateToRoute, navigateHome, navigateToDemoDraft, navigateToDemoNote, publicPageNav } =
    useAppNavigation({ navigate, runInTransition: startTransition });

  // The note the reader currently has open, read inside realtime handlers so the
  // Supabase channel is not re-subscribed every time a note is opened or closed.
  const selectedNoteIdRef = useRef<string | null>(null);

  // Issue #205: an open note deleted elsewhere closes only if the editor holds no
  // unsaved words. Otherwise the editor stays, and the writer decides.
  // The editor writes what it holds here; realtime handlers and render read it.
  const openDraftRef = useRef<OpenDraftState | null>(null);

  const {
    notes, setNotes, loading,
    tags, setTags,
    selectedTagIds, setSelectedTagIds,
    fadedNotesCount, refreshFadedNotesCount,
    conflicts, removeConflict, dismissConflict, offerConflicts, triggerSync, triggerCoalescedSync, reloadFromStorage, applyOptimistic,
  } = useNotesSync({
    userId: user?.id,
    keys,
    isHydrating,
    lateDownloads,
    openNoteIdRef: selectedNoteIdRef,
    onOpenNoteRemoved: (noteId) => {
      if (!holdsUnsavedDraft(openDraftRef, noteId)) replaceRoute({ name: 'library' });
    },
    // Sign-out drops the scroll offsets remembered for this session's history entries.
    onSignedOut: clearScrollMemory,
  });

  // PWA install prompt management
  const {
    shouldShowPrompt,
    triggerInstall,
    dismissPrompt,
    trackNoteCreated,
    shouldShowIOSGuide,
    dismissIOSGuide,
  } = useInstallPrompt();

  // Share Target handling
  const { sharedData, clearSharedData, hasStoredShare } = useShareTarget();

  // Issue #288: a lock saves what is on screen first; held words never outlive it.
  const { lockVaultAfterSaving, lockNow, lockAnyway, saveBeforeReload, retryHeldSavesRef } = useLockAfterSaving(lockVault);

  const {
    sessionSettings,
    vaultSettings,
    showSessionTimeoutModal,
    sessionMinutesRemaining,
    handleSessionStay,
    handleSessionSignOut,
  } = useSessionGuards({
    userId: user?.id,
    isEncryptionSetup,
    isUnlocked,
    isAccountSetup: setupScreen,
    lockVault: lockVaultAfterSaving,
    signOut,
    requestSignOut,
  });

  // Boot is auth, the vault row, the first key restore and the first notes read. Without
  // the restore, a reload would paint the unlock screen for the frames before the keys arrive.
  const bootPhase = useAppBoot(!fromPublicShell && (authLoading || vaultStatus === 'loading' || isRestoringKeys || loading));

  const { LoadedEditor, preloadEditorRoute, warmEditorRoute } = useEditorChunk();

  // `/n/<id>` is the note's address, so the open note is read off the route rather
  // than tracked next to it. A refresh reopens the note for free; there is no second
  // copy of "which note is open" to fall out of step with the URL.
  const selectedNoteId = route.name === 'note' ? route.noteId : null;
  selectedNoteIdRef.current = selectedNoteId;
  const { theme, toggleTheme: handleThemeToggle } = useAppTheme();

  // Search filters the visible library
  const {
    searchQuery,
    debouncedSearchQuery,
    isSearching,
    searchFocusToken,
    handleSearchChange,
    requestSearchFocus,
  } = useLibrarySearch();

  // Import state with progress tracking
  const { importProgress, handleExportJSON, handleExportMarkdown, handleImportFile, backupRestore } =
    useImport({ userId: user?.id, keys, notes, tags, setTags, reloadFromStorage, triggerCoalescedSync });

  // Settings modal state. Any vault transition or sign-out closes it.
  const [showSettingsModal, setShowSettingsModal] = useSettingsModalState(isUnlocked, Boolean(user));

  // Offboarding ("Letting Go") modal state
  const [showLettingGoModal, setShowLettingGoModal] = useState(false);
  if (!user && showLettingGoModal) setShowLettingGoModal(false);
  const [showWelcomeBack, setShowWelcomeBack] = useState(false);

  // Keyboard shortcuts modal state
  const [showShortcutsModal, setShowShortcutsModal] = useState(false);

  // Auth modal state (for landing page)
  const [showAuthModal, setShowAuthModal] = useState(initialAuthModal !== undefined);
  const [authModalMode, setAuthModalMode] = useState<'login' | 'signup'>(initialAuthModal ?? 'signup');

  const { shareRoute, dismissShareRoute } = useShareRoute();

  // Ref for stable note action callbacks (avoid re-creating handlers on every notes change)
  const notesRef = useRef(notes);
  notesRef.current = notes;

  // Redirect from /demo to library when user logs in.
  // Replaced, not pushed: Back from the library should not return to a demo the
  // user has already left behind.
  // Public pages name themselves in the tab; everything else keeps the shell's title.
  const documentTitle = routeToDocumentTitle(route);
  useEffect(() => {
    document.title = documentTitle;
  }, [documentTitle]);

  useEffect(() => {
    if (isDemo && user) {
      replaceRoute({ name: 'library' });
    }
  }, [isDemo, user, replaceRoute]);

  // Signed out, sign-in or sign-up is the likely next step (the Practice Space offers
  // both). Warm the Auth chunk so the modal opens without waiting (shell-size plan A2).
  useEffect(() => {
    if (!authLoading && !user) void AuthScreen.preload();
  }, [authLoading, user]);

  // On idle, or at once on a note card's pointer or focus: not the moment of unlock,
  // where it competed with decrypt and first render (shell-size plan C17).
  useEditorWarmup(Boolean(user && isEncryptionSetup && isUnlocked && view === 'library'), preloadEditorRoute);

  // Show WelcomeBackPrompt when user signs in during grace period
  useEffect(() => {
    if (user && isDeparting) {
      setShowWelcomeBack(true);
    }
  }, [user, isDeparting]);

  // A sign-in closes the auth modal. Auth never calls onClose on success, so before
  // this the flag stayed set: it kept the keyboard shortcuts off for the session and
  // would reopen the modal over a public page. Item 61, step 5 made it the common
  // path, since sign-in from the public shell mounts App with the modal open.
  useEffect(() => {
    if (user) setShowAuthModal(false);
  }, [user]);

  // Show auth modal for unauthenticated users with shared content
  useEffect(() => {
    if (!user && hasStoredShare) {
      setAuthModalMode('signup');
      setShowAuthModal(true);
    }
  }, [user, hasStoredShare]);

  useDemoMigration({
    userId: user?.id,
    keys,
    isHydrating,
    setNotes,
    setTags,
    onNoteCreated: (noteId) => navigate({ name: 'note', noteId }),
    triggerCoalescedSync,
  });

  useShareTargetNote({
    userId: user?.id,
    keys,
    sharedData,
    clearSharedData,
    setNotes,
    onNoteCreated: (noteId) => navigate({ name: 'note', noteId }),
    onNoteTracked: trackNoteCreated,
    runInTransition: startTransition,
    triggerCoalescedSync,
  });

  const {
    notes: displayNotes,
    matchedTermsByNoteId,
    isRankedSearch,
  } = useVisibleNoteSearch(notes, selectedTagIds, debouncedSearchQuery);

  const { arrangement, setBasis, setSort, view: libraryView, setView: setLibraryView } =
    useLibraryArrangement(user?.id ?? null);

  const selectedNoteRecord = notes.find((n) => n.id === selectedNoteId);
  // A note released on another device while the editor holds unsaved words resolves to
  // the last copy the editor saw, so the words stay on screen (issue #205).
  const { note: openNoteRecord, released: openNoteReleased } =
    useReleasedOpenNote(openDraftRef, selectedNoteId, selectedNoteRecord);
  const selectedNote = openNoteRecord?.decryptionFailed ? undefined : openNoteRecord;
  // `replaceRoute`, not a push: the reader arrived at `/n/<locked>`, and pushing `/`
  // would leave that address one Back away. Shared with note deletion and sync actions
  // so their callbacks keep a stable identity across App renders.
  const replaceWithLibrary = useCallback(() => replaceRoute({ name: 'library' }), [replaceRoute]);
  const { retryLockedNotes } = useLockedNotes({
    openNote: selectedNoteRecord,
    userId: user?.id,
    keys,
    reloadFromStorage,
    onLockedNoteOpened: replaceWithLibrary,
  });
  const handleRetryLockedNote = useCallback(() => {
    void retryLockedNotes();
  }, [retryLockedNotes]);

  // Back from a note puts focus on its card (or the nearest one left).
  const libraryNoteIds = useMemo(() => displayNotes.map((note) => note.id), [displayNotes]);
  const { noteOpenedFromLibrary } = useCardFocusReturn({
    openNoteId: selectedNoteId,
    isLibraryVisible: view === 'library',
    libraryNoteIds,
    searchInputId: LIBRARY_SEARCH_INPUT_ID,
  });

  const handleNoteClick = useCallback((id: string) => {
    noteOpenedFromLibrary(id);
    void warmEditorRoute().then(() => {
      navigateToRoute({ name: 'note', noteId: id });
    });
  }, [navigateToRoute, noteOpenedFromLibrary, warmEditorRoute]);

  // Back from a note is an ordinary navigation, not a history pop: the reader may
  // have arrived at `/n/<id>` directly, in which case there is nothing behind it.
  // The scroll offset is restored either way, because the router files it by history
  // entry rather than by address.
  const handleBack = () => {
    navigateToRoute({ name: 'library' });
  };

  const requestLibrarySearch = useCallback(() => {
    navigateToRoute({ name: 'library' });
    startTransition(() => {
      requestSearchFocus();
    });
    scheduleSearchFocus(LIBRARY_SEARCH_INPUT_ID);
  }, [navigateToRoute, requestSearchFocus, startTransition]);

  // The note is in IndexedDB before it reaches the list, and `setNotes` moves the list
  // version, so a refresh read meanwhile cannot drop it (PR #297).
  const createNote = useCallback(async (open: (noteId: string) => void): Promise<boolean> => {
    if (!user) return false;
    if (!keys) {
      toast.error('Please unlock your vault first');
      return false;
    }
    try {
      const newNote = await createEncryptedNote(user.id, '', '', keys);
      triggerCoalescedSync();
      trackNoteCreated(); // Track for install prompt engagement
      await warmEditorRoute();
      startTransition(() => {
        setNotes((prev) => withNotesFirst(prev, [newNote]));
        open(newNote.id);
      });
      return true;
    } catch (error) {
      console.error('Failed to create note:', error);
      toast.error('Could not start a new note. Try again.');
      return false;
    }
  }, [user, keys, setNotes, startTransition, trackNoteCreated, triggerCoalescedSync, warmEditorRoute]);

  const handleNewNote = useCallback(async () => {
    await createNote((noteId) => navigate({ name: 'note', noteId }));
  }, [createNote, navigate]);

  // Item 44: `/n/new`. Signed out, the landing page and sign-in show first; locked, the
  // unlock screen. Both are rendered below, and the create waits for them.
  useNewNoteRoute({
    requested: route.name === 'newNote',
    ready: Boolean(user && keys) && isUnlocked && isEncryptionSetup && !setupScreen && !recoveryScreen
      && !loading && !blocksWrites(schemaCompatibility),
    create: createNote,
    open: (noteId) => replaceRoute({ name: 'note', noteId }),
    // `createNote` has already said why.
    onFailed: () => replaceRoute({ name: 'library' }),
  });
  const opensSignInForNewNote = route.name === 'newNote' && !authLoading && !user;
  useEffect(() => {
    if (!opensSignInForNewNote) return;
    setAuthModalMode('login');
    setShowAuthModal(true);
  }, [opensSignInForNewNote]);


  const { handleNoteUpdate, handleNoteDelete, handleTogglePin } = useNoteActions({
    userId: user?.id,
    keys,
    notesRef,
    setNotes,
    refreshFadedNotesCount,
    openNoteIdRef: selectedNoteIdRef,
    onOpenNoteClosed: replaceWithLibrary,
    triggerCoalescedSync,
    applyOptimistic,
  });

  // Held saves (issue #288): words from a note the writer left whose save failed.
  // The store takes entries only while the vault is open for this user.
  const heldSaveCount = useHeldSaves().length;
  const hasOpenDraft = useCallback((noteId: string) => holdsUnsavedDraft(openDraftRef, noteId), []);
  const heldSavesOpen = Boolean(user) && isUnlocked;
  const heldSavesUserId = user?.id;
  useEffect(() => {
    if (!heldSavesOpen) {
      heldSaves.close();
      return;
    }
    heldSaves.open();
    void loadHeldSavesLayer().catch(() => {});
    return () => { heldSaves.close(); };
  }, [heldSavesOpen, heldSavesUserId]);

  // "Lock now": save first. If words are still unsaved, keep the vault open and say
  // so, with Retry, Copy and "Lock anyway". Once Retry or Copy has dealt with the last
  // of them, the lock the writer asked for goes ahead.
  const [lockHeldBack, setLockHeldBack] = useState(false);
  if (lockHeldBack && !isUnlocked) setLockHeldBack(false);
  const handleLockNow = async () => {
    if (await lockNow()) return;
    setShowSettingsModal(false);
    setLockHeldBack(true);
  };
  const handleLockAnyway = () => {
    setLockHeldBack(false);
    lockAnyway();
  };
  // Retry or Copy dealt with an entry. Once none are left, go ahead with the lock the
  // writer asked for, saving first like Lock now: an open Editor may hold new words.
  // If the writer has opened a note meanwhile, they went back to writing: drop the
  // pending lock rather than lock mid-sentence.
  const lockIfAllDealtWith = async () => {
    if (!lockHeldBack || heldSaves.getSnapshot().length > 0) return;
    if (heldSaves.hasOpenEditors()) {
      setLockHeldBack(false);
      toast('Not locked: a note is open.');
      return;
    }
    if (await lockNow()) setLockHeldBack(false);
  };
  const heldSavesNotice = user && (heldSaveCount > 0 || lockHeldBack) ? (
    <HeldSavesBoundary onLockAnyway={handleLockAnyway}>
    <Suspense fallback={null}>
      <HeldSavesLayer
        userId={user.id}
        keys={keys}
        notesRef={notesRef}
        tags={tags}
        setNotes={setNotes}
        saveNote={handleNoteUpdate}
        triggerCoalescedSync={triggerCoalescedSync}
        hasOpenDraft={hasOpenDraft}
        lockBlocked={lockHeldBack}
        onLockAnyway={handleLockAnyway}
        onDealtWith={() => { void lockIfAllDealtWith(); }}
        onTryLockAgain={() => { void handleLockNow(); }}
        retryHeldSavesRef={retryHeldSavesRef}
      />
    </Suspense>
    </HeldSavesBoundary>
  ) : null;

  // NoteCard owns inline recovery for pointer-triggered fades. The editor and
  // keyboard paths have no inline error surface, so they keep a single toast.
  const handleNoteDeleteWithToast = useCallback(async (id: string): Promise<boolean> => {
    const deleted = await handleNoteDelete(id);
    if (!deleted) toast.error('Failed to delete note');
    return deleted;
  }, [handleNoteDelete]);

  const { focusedNoteId, handleLibraryCardKeyDown } = useLibraryCardNavigation({
    notes: displayNotes,
    arrangement,
    isRankedSearch,
    onOpen: handleNoteClick,
    onTogglePin: handleTogglePin,
    onDelete: handleNoteDeleteWithToast,
  });

  const {
    fadedNotes,
    fadedNotesLoading,
    handleRestoreNote,
    handlePermanentDelete,
    handleEmptyFadedNotes,
    reloadFadedNotes,
  } = useFadedNotes({
    userId: user?.id,
    keys,
    isViewingFaded: view === 'faded',
    setNotes,
    refreshFadedNotesCount,
    triggerCoalescedSync,
    offerConflicts,
  });

  const handleFadedNotesClick = () => {
    if (!user) return;
    if (!keys) {
      toast.error('Please unlock your vault first');
      return;
    }
    navigateToRoute({ name: 'faded' });
  };

  const {
    activeConflict,
    isRetryingBlockedChanges,
    handleConflictResolve,
    handleConflictDismiss,
    handleRefresh,
    handleRetryBlockedChanges,
  } = useSyncActions({
    userId: user?.id,
    keys,
    reloadFromStorage,
    conflicts,
    removeConflict,
    dismissConflict,
    offerConflicts,
    triggerSync,
    openNoteId: selectedNoteId,
    openNoteIdRef: selectedNoteIdRef,
    onOpenNoteClosed: replaceWithLibrary,
  });

  const {
    showTagModal,
    editingTag,
    handleTagToggle,
    handleClearTagFilter,
    handleAddTag,
    handleEditTag,
    handleSaveTag,
    handleDeleteTag,
    handleCloseTagModal,
    handleNoteTagToggle,
  } = useTagActions({
    userId: user?.id,
    notes,
    tags,
    setNotes,
    setTags,
    setSelectedTagIds,
    triggerCoalescedSync,
  });

  // A search that finds nothing offers a way back: clear it, or, when a tag filter
  // narrows it, search every note with the same words. Focus goes to the search box.
  const handleClearSearch = useCallback(() => {
    handleSearchChange('');
    scheduleSearchFocus(LIBRARY_SEARCH_INPUT_ID);
  }, [handleSearchChange]);
  const selectedTagNames = useMemo(
    () => selectedTagIds.flatMap((id) => tags.find((tag) => tag.id === id)?.name ?? []),
    [selectedTagIds, tags]
  );
  const handleSearchAllNotes = () => {
    handleClearTagFilter();
    scheduleSearchFocus(LIBRARY_SEARCH_INPUT_ID);
  };

  // Card shortcuts are destructive (Delete fades a note), so they stay off while any
  // dialog is open. The roving-focus target check already rejects most of these, but
  // not every modal moves focus off the card when it opens.
  const isAnyModalOpen =
    showSettingsModal ||
    showLettingGoModal ||
    showWelcomeBack ||
    showShortcutsModal ||
    showAuthModal ||
    showTagModal;

  useAppShortcuts({
    // Setup and the recovery-key screen cover the library, so a stray `n` must not make a note behind them.
    enabled: Boolean(user) && !isAnyModalOpen && !recoveryScreen && !setupScreen && route.name !== 'newNote',
    view,
    onNewNote: () => { void handleNewNote(); },
    onFocusSearch: () => {
      requestSearchFocus();
      scheduleSearchFocus(LIBRARY_SEARCH_INPUT_ID);
    },
    onRequestLibrarySearch: requestLibrarySearch,
    onShowShortcuts: () => setShowShortcutsModal(true),
    onLibraryCardKeyDown: handleLibraryCardKeyDown,
  });

  // Item 29: a note address that no longer resolves. The editor used to `return null`
  // here, which left a blank page and a URL still claiming to point at a note. Wait
  // until the notes have actually loaded and the vault is open before deciding a note
  // is missing — otherwise a refresh would evict the reader from a note that was
  // simply still decrypting.
  // `selectedNoteRecord`, not `selectedNote`: a locked note (item 41) is present but
  // deliberately not opened, and it is not missing. Testing the filtered value would
  // fire this alongside the locked-note redirect above and tell the reader their note
  // is gone when it is sitting on the server, readable elsewhere.
  const missingNoteId =
    route.name === 'note' && user && isUnlocked && !loading && !openNoteRecord
      ? route.noteId
      : null;

  useEffect(() => {
    if (!missingNoteId) return;
    replaceRoute({ name: 'library' });
    toast('That note is no longer here.');
  }, [missingNoteId, replaceRoute]);


  // While boot resolves: blank for the boot delay, then the loader (shell-size plan
  // C7). This gate is also what keeps renderEntryScreen from painting the landing page
  // for a signed-in reader, since `user` is null until auth resolves.
  const bootScreen = appBootScreen(bootPhase, { authLoading, fromPublicShell });
  if (bootScreen === 'loader') return <LoadingFallback message={appLoadingMessage} />;
  if (bootScreen === 'blank') return <BootBlankScreen />;

  const accountModalProps = {
    theme,
    onThemeToggle: handleThemeToggle,
    notes,
    tags,
    showSettingsModal,
    onCloseSettings: () => setShowSettingsModal(false),
    onLetGoClick: () => setShowLettingGoModal(true),
    sessionSettings,
    vaultSettings,
    isVaultUnlocked: isUnlocked,
    onLockVault: () => { void handleLockNow(); },
    onPersistToLocal: persistToLocal,
    showLettingGoModal,
    onCloseLettingGo: () => setShowLettingGoModal(false),
    showSessionTimeoutModal,
    onSessionStay: handleSessionStay,
    onSessionSignOut: handleSessionSignOut,
    sessionMinutesRemaining,
  };

  const entryScreen = renderEntryScreen({
    route,
    theme,
    onThemeToggle: handleThemeToggle,
    isSignedIn: Boolean(user),
    isPasswordRecovery,
    onPasswordResetComplete: clearPasswordRecovery,
    shareRoute,
    onShareInvalid: () => {
      dismissShareRoute();
      replaceRoute({ name: 'library' });
    },
    nav: publicPageNav,
    onDemoDraftClick: navigateToDemoDraft,
    onDemoNoteClick: navigateToDemoNote,
    onDemoNoteStarted: () => replaceRoute({ name: 'demo' }),
    onSignIn: () => {
      setAuthModalMode('login');
      setShowAuthModal(true);
    },
    onSignUp: () => {
      setAuthModalMode('signup');
      setShowAuthModal(true);
    },
    onSettingsClick: () => setShowSettingsModal(true),
    authModal: { isOpen: showAuthModal, mode: authModalMode, onClose: () => setShowAuthModal(false) },
  });
  if (entryScreen) {
    // Held words are still held here, and Lock now works from Settings, so the notice shows too.
    return user && !isPasswordRecovery ? (
      <>
        {entryScreen}
        {heldSavesNotice}
        {isPublicPageRoute(route) && <AppModals scope="account" {...accountModalProps} />}
      </>
    ) : (
      entryScreen
    );
  }

  // renderEntryScreen returns the landing page whenever there is no user, so this is
  // unreachable. The guard is for the type checker, not for a case that happens.
  if (!user) return null;

  // The deployment guard and the vault, in that order.
  const accountGate = renderAccountGate({
    schemaCompatibility,
    isCheckingSchema,
    onRecheckSchema: recheckSchema,
    clientVersion,
    isCheckingClientVersion,
    onRecheckClientVersion: recheckClientVersion,
    vaultStatus,
    isUnlocked,
    recoveryScreen,
    setupScreen,
    onNoteQueued: triggerCoalescedSync,
  });
  if (accountGate) return accountGate;

  const handleReloadForUpdate = async () => {
    if (!(await saveBeforeReload())) {
      toast.error('Some edits are not saved yet. Retry or copy them before reloading.');
      return;
    }
    window.location.reload();
  };

  const clientUpdateBanner = isClientOutdated(clientVersion) ? (
    <SafeNoticeBoundary
      fallback={
        <div
          role="status"
          data-testid="client-update-banner"
          className="w-full px-4 py-2.5 flex flex-wrap items-center justify-between gap-3 text-sm"
          style={{
            background: 'var(--color-bg-secondary)',
            borderBottom: '1px solid var(--glass-border)',
            color: 'var(--color-text-secondary)',
          }}
        >
          <span>Update required to sync. Your edits stay on this device until you reload.</span>
          <button
            type="button"
            onClick={() => { void handleReloadForUpdate(); }}
            className="focus-ring px-3 py-1.5 rounded-[var(--radius-button)] text-xs font-medium"
            style={{ background: 'var(--color-cta-bg)', color: 'var(--color-cta-text)' }}
          >
            Reload to update
          </button>
        </div>
      }
    >
      <Suspense fallback={null}>
        <ClientUpdateBanner
          onRecheck={recheckClientVersion}
          isChecking={isCheckingClientVersion}
          onReload={handleReloadForUpdate}
        />
      </Suspense>
    </SafeNoticeBoundary>
  ) : null;

  // `/n/new` while the create runs; it replaces itself with `/n/<id>` or the library.
  if (route.name === 'newNote') {
    return <LoadingFallback message="Opening a new note..." />;
  }

  const editorModalProps = {
    ...accountModalProps,
    showTagModal,
    editingTag,
    onCloseTagModal: handleCloseTagModal,
    onSaveTag: handleSaveTag,
    onDeleteTag: handleDeleteTag,
    keys,
    activeConflict,
    onConflictResolve: handleConflictResolve,
    onConflictDismiss: handleConflictDismiss,
  };

  if (view === 'faded') {
    return (
      <>
      <FadedNotesScreen
        notes={fadedNotes}
        isLoading={fadedNotesLoading}
        onBack={navigateHome}
        onRestore={handleRestoreNote}
        onPermanentDelete={handlePermanentDelete}
        onEmptyAll={handleEmptyFadedNotes}
        theme={theme}
        onThemeToggle={handleThemeToggle}
        onSettingsClick={() => setShowSettingsModal(true)}
        banner={clientUpdateBanner}
      />
      {heldSavesNotice}
      {/* A delete here can open a conflict, and settling it can change this list. */}
      <AppModals
        scope="editor"
        {...editorModalProps}
        onConflictResolve={async (choice) => {
          await handleConflictResolve(choice);
          await reloadFadedNotes();
        }}
      />
      </>
    );
  }

  // Library View
  if (view === 'library') {
    return (
      <LibraryScreen
        banner={clientUpdateBanner ?? (notes.length >= RECOVERY_REMINDER_NOTES && (
          <SafeNoticeBoundary fallback={null}>
            <Suspense fallback={null}>
              <RecoveryKeyReminder />
            </Suspense>
          </SafeNoticeBoundary>
        ))}
        header={{
          theme,
          onThemeToggle: handleThemeToggle,
          onNewNote: handleNewNote,
          searchFocusToken,
          searchQuery,
          onSearchChange: handleSearchChange,
          onExportJSON: handleExportJSON,
          onExportMarkdown: handleExportMarkdown,
          onImportFile: handleImportFile,
          onSettingsClick: () => setShowSettingsModal(true),
          onFadedNotesClick: handleFadedNotesClick,
          fadedNotesCount,
          onRetryBlockedChanges: handleRetryBlockedChanges,
          isRetryingBlockedChanges,
        }}
        tagFilter={{
          tags,
          selectedTagIds,
          onTagToggle: handleTagToggle,
          onClearFilter: handleClearTagFilter,
          onAddTag: handleAddTag,
          onEditTag: handleEditTag,
        }}
        library={{
          footerRef: libraryFooterRef,
          notes: displayNotes,
          onNoteClick: handleNoteClick,
          onRetryLockedNote: handleRetryLockedNote,
          onNoteDelete: handleNoteDelete,
          onTogglePin: handleTogglePin,
          onNewNote: handleNewNote,
          onRefresh: handleRefresh,
          searchQuery: debouncedSearchQuery,
          searchMatchTerms: matchedTermsByNoteId,
          isRankedSearch,
          isSearching,
          onClearSearch: handleClearSearch,
          filterTagNames: selectedTagNames,
          onSearchAllNotes: handleSearchAllNotes,
          isLoading: loading && notes.length === 0,
          focusedNoteId,
          arrangement,
          onBasisChange: setBasis,
          onSortChange: setSort,
          view: libraryView,
          onViewChange: setLibraryView,
        }}
        footer={{
          ref: libraryFooterRef,
          onChangelogClick: publicPageNav.onChangelogClick,
          onRoadmapClick: publicPageNav.onRoadmapClick,
          onCompareClick: publicPageNav.onCompareClick,
          onShortcutsClick: () => setShowShortcutsModal(true),
          onPrivacyClick: publicPageNav.onPrivacyClick,
          onTermsClick: publicPageNav.onTermsClick,
          onSupportClick: publicPageNav.onSupportClick,
        }}
        modals={
          <>
          {heldSavesNotice}
          <AppModals
            scope="library"
            {...editorModalProps}
            showWelcomeBack={showWelcomeBack}
            daysUntilRelease={daysUntilRelease}
            onDismissWelcomeBack={() => setShowWelcomeBack(false)}
            importProgress={importProgress}
            backupRestore={backupRestore}
            shouldShowInstallPrompt={shouldShowPrompt}
            onInstall={triggerInstall}
            onDismissInstall={dismissPrompt}
            shouldShowIOSGuide={shouldShowIOSGuide}
            onDismissIOSGuide={dismissIOSGuide}
            showShortcutsModal={showShortcutsModal}
            onCloseShortcuts={() => setShowShortcutsModal(false)}
          />
          </>
        }
      />
    );
  }

  // Editor View
  if (view === 'editor' && selectedNote) {
    return (
      <NoteEditorView
        note={selectedNote}
        tags={tags}
        userId={user.id}
        theme={theme}
        onBack={handleBack}
        onRequestSearch={requestLibrarySearch}
        onNewNote={() => { void handleNewNote(); }}
        onUpdate={handleNoteUpdate}
        onDelete={handleNoteDeleteWithToast}
        onToggleTag={handleNoteTagToggle}
        releasedElsewhere={openNoteReleased}
        // Retry on a note released elsewhere: the Editor writes the words into a new
        // note (utils/keepReleasedDraft) rather than back into the released one. That
        // leaves the other device's choice standing (the note stays in its Faded
        // Notes, or stays gone) and still keeps every word. `replaceRoute`, so Back
        // does not return to an address that no longer resolves.
        vaultKeys={keys}
        onKeptReleasedDraft={(kept) => {
          setNotes((prev) => withNotesFirst(prev, [kept]));
          replaceRoute({ name: 'note', noteId: kept.id });
          triggerCoalescedSync();
        }}
        // "Load changes" replaced the writer's unsaved words with another device's:
        // they were kept as a new note (issue #284). It joins the list; the open note
        // stays open.
        onKeptReplacedDraft={(kept) => {
          setNotes((prev) => withNotesFirst(prev, [kept]));
          triggerCoalescedSync();
        }}
        // Let go: `replaceRoute`, for the same reason as Keep.
        onLetGoReleasedDraft={() => replaceRoute({ name: 'library' })}
        onDraftStateChange={(state) => { openDraftRef.current = state; }}
        onCreateTag={handleAddTag}
        onThemeToggle={handleThemeToggle}
        onSettingsClick={() => setShowSettingsModal(true)}
        loadedEditor={LoadedEditor}
        banner={clientUpdateBanner}
        modals={<>{heldSavesNotice}<AppModals scope="editor" {...editorModalProps} /></>}
      />
    );
  }

  // Reached for the single frame between a note address failing to resolve and the
  // effect above replacing it with the library. Never a blank page.
  return <LoadingFallback />;
}

export default App;
