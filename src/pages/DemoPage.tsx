/**
 * DemoPage
 *
 * Full-featured demo experience for Yidhan.
 * Users can create notes, use tags, and experience the full editor
 * without signing up. Notes persist in localStorage.
 *
 * Shows soft signup prompts after engagement thresholds
 * (3+ notes AND 5+ minutes).
 */

import { useNoteSearchResults } from '../hooks/useNoteSearch';
import toast from 'react-hot-toast';
import { UNDO_TOAST_MS } from '../utils/undoToast';
import { useAppShortcuts } from '../hooks/useAppShortcuts';
import { useLibraryCardNavigation } from '../hooks/useLibraryCardNavigation';
import { useLibraryArrangement, PRACTICE_SPACE_SCOPE } from '../hooks/useLibraryArrangement';
import { useCardFocusReturn } from '../hooks/useCardFocusReturn';
import { useState, useCallback, useEffect, useMemo, Suspense, useRef } from 'react';
import type { Note, Tag, Theme, TagColor } from '../types';
import { useDemoState } from '../hooks/useDemoState';
import { hasPracticeWork } from '../services/demoStorage';
import { useSoftPrompt } from '../hooks/useSoftPrompt';
import { ImpermanenceRibbon } from '../components/demo/ImpermanenceRibbon';
import { InvitationModal } from '../components/demo/InvitationModal';
import { ChapteredLibrary } from '../components/ChapteredLibrary';
import { TagFilterBar } from '../components/TagFilterBar';
import { Footer } from '../components/Footer';
import { HeaderShell } from '../components/HeaderShell';
import { LoadingFallback } from '../components/LoadingFallback';
import { Logo } from '../components/Logo';
import { DEMO_SEARCH_INPUT_ID, scheduleSearchFocus } from '../utils/searchFocus';
import { signalSearchIntent } from '../utils/miniSearchRuntime';
import { lazyWithRetry } from '../utils/lazyWithRetry';
import { getLoadedEditorComponent, loadEditorComponent } from '../utils/editorLoader';
import { useEditorWarmup } from '../hooks/useEditorWarmup';

// Lazy load heavy components
const Editor = lazyWithRetry(loadEditorComponent);
const TagModal = lazyWithRetry(() =>
  import('../components/TagModal').then((module) => ({ default: module.TagModal }))
);
const KeyboardShortcutsModal = lazyWithRetry(() =>
  import('../components/KeyboardShortcutsModal').then((module) => ({ default: module.KeyboardShortcutsModal }))
);

// Demo-specific user ID (used internally, not a real user)
const DEMO_USER_ID = 'demo-user';
let lastHandledDemoSearchFocusToken = 0;

interface DemoPageProps {
  onSignUp: () => void;
  /**
   * Arrive with an empty note already open (item 45). `/demo/new` is what the mobile
   * "Start writing" button reaches, so one tap lands on a blinking caret.
   */
  startWithNewNote?: boolean;
  /** Called once the arrival note exists, so the address can drop back to `/demo`. */
  onNewNoteStarted?: () => void;
  /** Open an existing practice note directly on arrival (`/demo/n/<id>`). */
  initialNoteId?: string;
  /** Called once the initial note arrival intent is handled, so the address drops back to `/demo`. */
  onInitialNoteOpened?: () => void;
  onSignIn: () => void;
  /** Whether the parent auth modal is currently open over the Practice Space. */
  isAuthModalOpen?: boolean;
  theme: Theme;
  onThemeToggle: () => void;
  onHomeClick: () => void;
  onChangelogClick: () => void;
  onRoadmapClick: () => void;
  onCompareClick: () => void;
  onPrivacyClick: () => void;
  onTermsClick: () => void;
  onSupportClick: () => void;
}

export function DemoPage({
  onSignUp,
  startWithNewNote = false,
  onNewNoteStarted,
  initialNoteId,
  onInitialNoteOpened,
  onSignIn,
  isAuthModalOpen = false,
  theme,
  onThemeToggle,
  onHomeClick,
  onChangelogClick,
  onRoadmapClick,
  onCompareClick,
  onPrivacyClick,
  onTermsClick,
  onSupportClick,
}: DemoPageProps) {
  const libraryFooterRef = useRef<HTMLElement>(null);
  // Demo state management
  const {
    notes,
    tags,
    metadata,
    loading,
    createNote,
    updateNote,
    deleteNote,
    restoreNote,
    ensureStarterNote,
    createTag,
    updateTag,
    deleteTag,
    addTagToNote,
    removeTagFromNote,
    dismissPrompt,
    dismissRibbon,
    userNoteCount,
  } = useDemoState();

  // View state
  const [view, setView] = useState<'library' | 'editor'>('library');
  const [selectedNoteId, setSelectedNoteId] = useState<string | null>(null);

  // Tag modal state
  const [showTagModal, setShowTagModal] = useState(false);
  const [editingTag, setEditingTag] = useState<Tag | null>(null);

  // Shortcuts modal state
  const [showShortcutsModal, setShowShortcutsModal] = useState(false);

  // Soft prompt logic — never opens while writing in the editor or behind another dialog.
  const {
    shouldShowPrompt,
    shouldShowRibbon,
    noteCount,
  } = useSoftPrompt({
    metadata,
    userNoteCount,
    suppressed: view === 'editor' || showTagModal || showShortcutsModal || isAuthModalOpen,
    onDismissPrompt: dismissPrompt,
    onDismissRibbon: dismissRibbon,
  });

  // The invitation shows at most once per browser (design critique K11). Once it
  // opens it stays open until answered, and the dismissal is stored straight away,
  // so a reload or a later visit never brings it back.
  const [isInvitationOpen, setIsInvitationOpen] = useState(false);
  if (shouldShowPrompt && !isInvitationOpen) {
    setIsInvitationOpen(true);
  }
  useEffect(() => {
    if (isInvitationOpen) dismissPrompt();
  }, [isInvitationOpen, dismissPrompt]);

  // First-run: show welcome intro until user creates their first note
  const hasOnlyStarterNotes = notes.length > 0 && notes.every((n) => n.id.startsWith('starter-'));

  // Anything the reader made — a note of their own, or a starter they edited. It is
  // exactly what a migration would carry, so the CTA never offers to keep nothing.
  const hasPracticeWorkToKeep = useMemo(() => hasPracticeWork(notes), [notes]);

  // Search filters the visible library
  const [searchQuery, setSearchQuery] = useState('');
  const [debouncedSearchQuery, setDebouncedSearchQuery] = useState('');
  const [searchFocusToken, setSearchFocusToken] = useState(0);
  const searchTimeoutRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const clearSearchTimeout = useCallback(() => {
    if (searchTimeoutRef.current) {
      clearTimeout(searchTimeoutRef.current);
      searchTimeoutRef.current = null;
    }
  }, []);

  // Tag filter state
  const [selectedTagIds, setSelectedTagIds] = useState<string[]>([]);

  // Get selected note
  const selectedNote = useMemo(() => {
    if (!selectedNoteId) return null;
    return notes.find((n) => n.id === selectedNoteId) ?? null;
  }, [notes, selectedNoteId]);

  const [LoadedEditor, setLoadedEditor] = useState(() => getLoadedEditorComponent());
  const preloadEditorRoute = useCallback(async () => {
    if (getLoadedEditorComponent()) {
      return;
    }

    try {
      await loadEditorComponent();
    } catch {
      // Fall back to the lazy boundary if the chunk cannot be preloaded.
    }
  }, []);

  const warmEditorRoute = useCallback(async () => {
    const loadedEditor = getLoadedEditorComponent();
    if (loadedEditor) {
      setLoadedEditor(() => loadedEditor);
      return;
    }

    await preloadEditorRoute();

    const preloadedEditor = getLoadedEditorComponent();
    if (preloadedEditor) {
      setLoadedEditor(() => preloadedEditor);
    }
  }, [preloadEditorRoute]);

  // On idle or on a card's pointer or focus, as in the signed-in library (C17).
  useEditorWarmup(view === 'library', preloadEditorRoute);

  // Tag-filtered notes (pre-search baseline)
  const tagFilteredNotes = useMemo(() => {
    if (selectedTagIds.length === 0) return notes;

    return notes.filter((note) => {
      const noteTagIds = note.tags.map((t) => t.id);
      return selectedTagIds.every((tagId) => noteTagIds.includes(tagId));
    });
  }, [notes, selectedTagIds]);

  // Debounced search handler
  const handleSearchChange = useCallback((query: string) => {
    setSearchQuery(query);

    clearSearchTimeout();

    if (!query.trim()) {
      setDebouncedSearchQuery('');
      return;
    }

    searchTimeoutRef.current = setTimeout(() => {
      searchTimeoutRef.current = null;
      setDebouncedSearchQuery(query);
    }, 300);
  }, [clearSearchTimeout]);

  // Clean up search timeout on unmount
  useEffect(() => {
    return clearSearchTimeout;
  }, [clearSearchTimeout]);

  // Apply debounced search on top of tag-filtered notes.
  // Practice Space skips idle preload so MiniSearch is not requested before
  // a visitor focuses search, hits Cmd/Ctrl+K, or types a query (A4).
  const {
    notes: displayNotes,
    matchedTermsByNoteId,
    isRankedSearch,
  } = useNoteSearchResults(tagFilteredNotes, debouncedSearchQuery, { preloadOnIdle: false });

  const isSearching = debouncedSearchQuery.trim().length > 0;

  // Monotonic token so a late async editor-chunk load (e.g. from `/demo/n/<id>`)
  // never overrides a note the visitor opened or left in the meantime.
  const openIntentRef = useRef(0);
  const isMountedRef = useRef(true);
  useEffect(() => {
    isMountedRef.current = true;
    return () => {
      isMountedRef.current = false;
    };
  }, []);

  // Handlers - defined before effects that use them
  const handleNewNote = useCallback(async () => {
    const openToken = ++openIntentRef.current;
    const newNote = createNote({
      title: '',
      content: '',
      pinned: false,
      tagIds: [],
    });
    await warmEditorRoute();
    if (!isMountedRef.current || openIntentRef.current !== openToken) return;
    setSelectedNoteId(newNote.id);
    setView('editor');
  }, [createNote, warmEditorRoute]);
  // Create the arrival note exactly once. The guard is a ref rather than state
  // because Strict Mode runs the effect twice, and a second note would be a second
  // empty draft the reader never asked for.
  const hasStartedArrivalNote = useRef(false);
  useEffect(() => {
    if (!startWithNewNote || loading || hasStartedArrivalNote.current) return;
    hasStartedArrivalNote.current = true;
    void handleNewNote().then(() => {
      if (isMountedRef.current) onNewNoteStarted?.();
    });
  }, [startWithNewNote, loading, handleNewNote, onNewNoteStarted]);

  // Open a sample note when arriving via `/demo/n/<id>`. If it is already in storage
  // (untouched or edited), open it as-is. If it is a current starter missing from storage
  // (deleted or pre-2026-11-10 storage), add just that one starter and open it. Ignore a
  // late chunk load if the visitor opened or left another note while the editor loaded.
  const handledInitialNoteId = useRef<string | null>(null);
  useEffect(() => {
    if (!initialNoteId) {
      handledInitialNoteId.current = null;
      return;
    }
    if (loading || handledInitialNoteId.current === initialNoteId) return;
    handledInitialNoteId.current = initialNoteId;
    const target = notes.find((n) => n.id === initialNoteId) ?? ensureStarterNote(initialNoteId);
    if (!target) {
      onInitialNoteOpened?.();
      return;
    }
    const openToken = ++openIntentRef.current;
    void warmEditorRoute().then(() => {
      if (!isMountedRef.current) return;
      onInitialNoteOpened?.();
      if (openIntentRef.current !== openToken) return;
      setSelectedNoteId(target.id);
      setView('editor');
    });
  }, [initialNoteId, loading, notes, ensureStarterNote, warmEditorRoute, onInitialNoteOpened]);

  // Back from a note puts focus on its card (or the nearest one left).
  const libraryNoteIds = useMemo(() => displayNotes.map((note) => note.id), [displayNotes]);
  const { noteOpenedFromLibrary } = useCardFocusReturn({
    openNoteId: view === 'editor' ? selectedNoteId : null,
    isLibraryVisible: view === 'library' && !loading,
    libraryNoteIds,
    searchInputId: DEMO_SEARCH_INPUT_ID,
  });

  const handleNoteClick = useCallback((id: string) => {
    noteOpenedFromLibrary(id);
    const openToken = ++openIntentRef.current;
    void warmEditorRoute().then(() => {
      if (!isMountedRef.current || openIntentRef.current !== openToken) return;
      setSelectedNoteId(id);
      setView('editor');
    });
  }, [noteOpenedFromLibrary, warmEditorRoute]);

  const handleBack = () => {
    openIntentRef.current += 1;
    setView('library');
    setSelectedNoteId(null);
  };

  const handleRequestSearch = useCallback(() => {
    openIntentRef.current += 1;
    setView('library');
    setSelectedNoteId(null);
    setSearchFocusToken((prev) => prev + 1);
  }, []);

  const handleNoteUpdate = useCallback(
    async (updatedNote: Note): Promise<void> => {
      updateNote(updatedNote.id, {
        title: updatedNote.title,
        content: updatedNote.content,
        pinned: updatedNote.pinned,
      });
    },
    [updateNote]
  );

  const handleNoteDelete = useCallback(
    (id: string): boolean => {
      const deletedNote = notes.find((note) => note.id === id);
      if (!deletedNote || !deleteNote(id)) return false;

      if (selectedNoteId === id) {
        setView('library');
        setSelectedNoteId(null);
      }

      toast(
        (t) => (
          <div className="flex items-center gap-3">
            <span>Note removed from practice space</span>
            <button type="button"
              onClick={() => {
                toast.dismiss(t.id);
                if (restoreNote(deletedNote)) {
                  toast.success('Note restored');
                } else {
                  toast.error("Couldn't restore the note.");
                }
              }}
              className="px-2 py-1 text-sm font-medium rounded-[var(--radius-button)] transition-colors"
              style={{
                background: 'var(--color-cta-bg)',
                color: 'var(--color-cta-text)',
              }}
            >
              Undo
            </button>
          </div>
        ),
        { duration: UNDO_TOAST_MS }
      );
      return true;
    },
    [deleteNote, notes, restoreNote, selectedNoteId]
  );

  const handleTogglePin = useCallback(
    (id: string, pinned: boolean) => {
      updateNote(id, { pinned });
    },
    [updateNote]
  );

  // Only the View choice here: the Practice Space keeps the default arrangement.
  const { view: libraryView, setView: setLibraryView } = useLibraryArrangement(PRACTICE_SPACE_SCOPE);

  const { focusedNoteId, handleLibraryCardKeyDown } = useLibraryCardNavigation({
    notes: displayNotes,
    isRankedSearch,
    onOpen: handleNoteClick,
    onTogglePin: handleTogglePin,
    onDelete: handleNoteDelete,
  });

  // `searchFocusToken` is DemoPage state but `lastHandledDemoSearchFocusToken` is
  // module scope, so the token survives a DemoPage unmount while the state resets to
  // 0. Routing Cmd/Ctrl+K through the token therefore went dead after leaving and
  // returning to /demo. Focus the input directly, as App.tsx does; the token stays for
  // the editor-to-library request, which is what it was built for.
  useAppShortcuts({
    enabled: !showTagModal && !showShortcutsModal && !isInvitationOpen && !isAuthModalOpen,
    view,
    onNewNote: () => { void handleNewNote(); },
    onFocusSearch: () => scheduleSearchFocus(DEMO_SEARCH_INPUT_ID),
    onRequestLibrarySearch: handleRequestSearch,
    onShowShortcuts: () => setShowShortcutsModal(true),
    onLibraryCardKeyDown: handleLibraryCardKeyDown,
  });

  const handleNoteTagToggle = useCallback(
    (noteId: string, tagId: string) => {
      const note = notes.find((n) => n.id === noteId);
      if (!note) return;

      const hasTag = note.tags.some((t) => t.id === tagId);
      if (hasTag) {
        removeTagFromNote(noteId, tagId);
      } else {
        addTagToNote(noteId, tagId);
      }
    },
    [notes, addTagToNote, removeTagFromNote]
  );

  // Tag filter handlers
  const handleTagToggle = (tagId: string) => {
    // Tag toggle preserves search query — displayNotes re-filters via useMemo
    setSelectedTagIds((prev) =>
      prev.includes(tagId) ? prev.filter((id) => id !== tagId) : [...prev, tagId]
    );
  };

  const handleClearTagFilter = () => {
    setSelectedTagIds([]);
  };

  // A search that finds nothing offers a way back, as in the signed-in library.
  const handleClearSearch = () => {
    handleSearchChange('');
    scheduleSearchFocus(DEMO_SEARCH_INPUT_ID);
  };
  const selectedTagNames = useMemo(
    () => selectedTagIds.flatMap((id) => tags.find((tag) => tag.id === id)?.name ?? []),
    [selectedTagIds, tags]
  );
  const handleSearchAllNotes = () => {
    setSelectedTagIds([]);
    scheduleSearchFocus(DEMO_SEARCH_INPUT_ID);
  };

  const handleAddTag = () => {
    setShowTagModal(true);
  };

  const handleEditTag = (tag: Tag) => {
    setEditingTag(tag);
    setShowTagModal(true);
  };

  const handleSaveTag = useCallback(
    async (name: string, color: TagColor) => {
      if (editingTag) {
        updateTag(editingTag.id, { name, color });
      } else {
        createTag({ name, color });
      }
      setEditingTag(null);
      setShowTagModal(false);
    },
    [editingTag, createTag, updateTag]
  );

  const handleDeleteTag = useCallback(async () => {
    if (editingTag) {
      deleteTag(editingTag.id);
      setSelectedTagIds((prev) => prev.filter((id) => id !== editingTag.id));
    }
    setEditingTag(null);
    setShowTagModal(false);
  }, [editingTag, deleteTag]);

  const handleCloseTagModal = () => {
    setShowTagModal(false);
    setEditingTag(null);
  };

  // Loading state
  if (loading) {
    return <LoadingFallback message="Preparing your space..." />;
  }

  // Shared modals (rendered once, regardless of view)
  const sharedModals = (
    <>
      {/* Tag Modal */}
      {showTagModal && (
        <Suspense fallback={null}>
          <TagModal
            isOpen={showTagModal}
            onClose={handleCloseTagModal}
            onSave={handleSaveTag}
            onDelete={handleDeleteTag}
            editingTag={editingTag}
            existingTags={tags}
          />
        </Suspense>
      )}

      {/* Invitation Modal */}
      {isInvitationOpen && (
        <InvitationModal
          noteCount={noteCount}
          onSignUp={() => {
            setIsInvitationOpen(false);
            onSignUp();
          }}
          onDismiss={() => setIsInvitationOpen(false)}
        />
      )}

      {/* Keyboard Shortcuts Modal */}
      {showShortcutsModal && (
        <Suspense fallback={null}>
          <KeyboardShortcutsModal
            isOpen={showShortcutsModal}
            onClose={() => setShowShortcutsModal(false)}
          />
        </Suspense>
      )}
    </>
  );

  // Editor view
  if (view === 'editor' && selectedNote) {
    return (
      <>
        {LoadedEditor ? (
          // One Editor per note, as in NoteEditorView (issue #288).
          <LoadedEditor
            key={selectedNote.id}
            note={selectedNote}
            tags={tags}
            userId={DEMO_USER_ID}
            onBack={handleBack}
            onRequestSearch={handleRequestSearch}
            onUpdate={handleNoteUpdate}
            onDelete={handleNoteDelete}
            onToggleTag={handleNoteTagToggle}
            onCreateTag={handleAddTag}
            theme={theme}
            onThemeToggle={onThemeToggle}
            onSettingsClick={onSignUp} // Settings opens signup in demo
            isDemo // Hide share functionality
          />
        ) : (
          <Suspense fallback={<LoadingFallback message="Loading editor..." />}>
            <Editor
              key={selectedNote.id}
              note={selectedNote}
              tags={tags}
              userId={DEMO_USER_ID}
              onBack={handleBack}
              onRequestSearch={handleRequestSearch}
              onUpdate={handleNoteUpdate}
              onDelete={handleNoteDelete}
              onToggleTag={handleNoteTagToggle}
              onCreateTag={handleAddTag}
              theme={theme}
              onThemeToggle={onThemeToggle}
              onSettingsClick={onSignUp} // Settings opens signup in demo
              isDemo // Hide share functionality
            />
          </Suspense>
        )}
        {sharedModals}
      </>
    );
  }

  // Library view
  return (
    <>
      <div
        className="min-h-screen flex flex-col"
        style={{ background: 'var(--page-background)' }}
      >
        {/* Impermanence Ribbon */}
        {shouldShowRibbon && (
          <ImpermanenceRibbon onSignUp={onSignUp} onDismiss={dismissRibbon} />
        )}

        {/* Header */}
        <DemoHeader
          theme={theme}
          onThemeToggle={onThemeToggle}
          onNewNote={handleNewNote}
          showKeepCta={hasPracticeWorkToKeep && !shouldShowRibbon}
          onKeep={onSignUp}
          searchFocusToken={searchFocusToken}
          searchQuery={searchQuery}
          onSearchChange={handleSearchChange}
          onSignIn={onSignIn}
          onHomeClick={onHomeClick}
        />

        <div
          className="w-full flex-1 flex flex-col relative"
          style={{ maxWidth: '1400px', margin: '0 auto' }}
        >
        {/* Tag Filter Bar */}
        <TagFilterBar
          tags={tags}
          selectedTagIds={selectedTagIds}
          onTagToggle={handleTagToggle}
          onClearFilter={handleClearTagFilter}
          onAddTag={handleAddTag}
          onEditTag={handleEditTag}
        />

        {/* One account invitation at a time. While the ribbon shows, it carries the
            invitation. Once dismissed, the header carries it from 768px up; below that
            row 1 has no room beside New note and Sign in, so it sits here. */}
        {hasPracticeWorkToKeep && !shouldShowRibbon && (
          <div className="md:hidden px-4 pt-2 text-center">
            <button
              type="button"
              onClick={onSignUp}
              data-testid="demo-keep-cta-phone"
              className="text-sm font-medium underline decoration-1 underline-offset-4 decoration-[var(--color-accent-muted)] rounded-[var(--radius-button)] focus:outline-none focus-visible:ring-2 focus-visible:ring-[var(--color-accent)]"
              style={{ background: 'none', border: 'none', color: 'var(--color-accent-text)', fontFamily: 'var(--font-ui)' }}
            >
              Create an account to keep your notes
            </button>
          </div>
        )}

        {/* First-run welcome — disappears once user creates a note */}
        {hasOnlyStarterNotes && (
          <div
            className="text-center px-6 pt-4 pb-2"
            style={{
              animation: 'fade-in 0.6s ease-out backwards',
              animationDelay: '0.15s',
            }}
          >
            <p
              className="text-lg sm:text-xl"
              style={{
                fontFamily: 'var(--font-display)',
                color: 'var(--color-text-primary)',
                fontWeight: 500,
                letterSpacing: '-0.01em',
              }}
            >
              Write and edit notes without an account
            </p>
            <p
              className="text-sm mt-1.5"
              style={{
                fontFamily: 'var(--font-ui)',
                color: 'var(--color-text-secondary)',
              }}
            >
              These starter notes are yours to edit, delete, or ignore
            </p>
          </div>
        )}

        <ChapteredLibrary
          footerRef={libraryFooterRef}
          notes={displayNotes}
          onNoteClick={handleNoteClick}
          onNoteDelete={handleNoteDelete}
          onTogglePin={handleTogglePin}
          onNewNote={handleNewNote}
          searchQuery={debouncedSearchQuery}
          searchMatchTerms={matchedTermsByNoteId}
          isRankedSearch={isRankedSearch}
          isSearching={isSearching}
          onClearSearch={handleClearSearch}
          filterTagNames={selectedTagNames}
          onSearchAllNotes={handleSearchAllNotes}
          focusedNoteId={focusedNoteId}
          view={libraryView}
          onViewChange={setLibraryView}
        />
        </div>

        {/* Footer */}
        <Footer
          ref={libraryFooterRef}
          onChangelogClick={onChangelogClick}
          onRoadmapClick={onRoadmapClick}
          onCompareClick={onCompareClick}
          onShortcutsClick={() => setShowShortcutsModal(true)}
          onPrivacyClick={onPrivacyClick}
          onTermsClick={onTermsClick}
          onSupportClick={onSupportClick}
        />
      </div>
      {sharedModals}
    </>
  );
}

// ============================================================================
// Demo Header Component
// ============================================================================

const isMac = typeof navigator !== 'undefined' && navigator.platform.toUpperCase().indexOf('MAC') >= 0;
const searchShortcutHint = isMac ? '\u2318K' : 'Ctrl+K';

interface DemoHeaderProps {
  theme: Theme;
  onThemeToggle: () => void;
  onNewNote: () => void;
  /**
   * Carrying the practice work into an account is the Practice Space's primary
   * action (item 46), so it lives in the header rather than only in a dismissible
   * ribbon and a modal that waits for three notes and five minutes. It appears once
   * there is something to keep and the ribbon (which carries the same invitation)
   * is dismissed. It is accent text, so New note stays the one filled button.
   */
  showKeepCta: boolean;
  onKeep: () => void;
  searchFocusToken: number;
  searchQuery: string;
  onSearchChange: (query: string) => void;
  onSignIn: () => void;
  onHomeClick: () => void;
}

function DemoHeader({
  theme,
  onThemeToggle,
  onNewNote,
  showKeepCta,
  onKeep,
  searchFocusToken,
  searchQuery,
  onSearchChange,
  onSignIn,
  onHomeClick,
}: DemoHeaderProps) {
  const searchRef = useRef<HTMLInputElement>(null);
  const [isSearchFocused, setIsSearchFocused] = useState(false);

  useEffect(() => {
    if (searchFocusToken === 0 || searchFocusToken === lastHandledDemoSearchFocusToken) {
      return;
    }

    lastHandledDemoSearchFocusToken = searchFocusToken;
    signalSearchIntent();

    const frame = window.requestAnimationFrame(() => {
      searchRef.current?.focus();
    });

    return () => window.cancelAnimationFrame(frame);
  }, [searchFocusToken]);

  return (
    <HeaderShell
      theme={theme}
      onThemeToggle={onThemeToggle}
      onSignIn={onSignIn}
      // Measured at 768px and up: logo, label, New note, theme, Sign in and the
      // invitation (once the ribbon is dismissed) take about 740px with padding. The
      // search box needs about 280px more with its margins, so it joins row 1 only
      // from 1024px (Tailwind lg). Below that it has its own row, as on a phone.
      centerInlineFrom="lg"
      leftContent={
        <div
          className="flex items-center gap-2 sm:gap-3"
          style={{ userSelect: 'none' }}
        >
          <Logo onClick={onHomeClick} />
          <span
            className="hidden sm:inline text-base"
            style={{
              fontFamily: 'var(--font-display)',
              color: 'var(--color-accent-text)',
              letterSpacing: '0.02em',
            }}
          >
            Practice space
          </span>
        </div>
      }
      center={
        <div className="flex items-center w-full lg:justify-center">
          {/* min-w-0 here and w-0 on the input let the box shrink with its zone
              instead of spilling over its neighbours. */}
          <div className="flex-1 min-w-0 lg:max-w-[420px] relative">
            <div
              className="flex items-center gap-2 sm:gap-3 px-3 sm:px-4 py-2 rounded-full transition-all duration-300"
              style={{
                background: 'var(--color-bg-secondary)',
                border: isSearchFocused
                  ? '1px solid var(--color-accent)'
                  : '1px solid var(--color-input-border)',
              }}
            >
              <svg
                className="size-4 shrink-0"
                fill="none"
                stroke="currentColor"
                viewBox="0 0 24 24"
                style={{ color: isSearchFocused ? 'var(--color-accent)' : 'var(--color-text-tertiary)' }}
              >
                <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M21 21l-6-6m2-5a7 7 0 11-14 0 7 7 0 0114 0z" />
              </svg>
              <input
                id={DEMO_SEARCH_INPUT_ID}
                ref={searchRef}
                type="text"
                value={searchQuery}
                onChange={(e) => onSearchChange(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === 'Escape') {
                    e.preventDefault();
                    onSearchChange('');
                    e.currentTarget.blur();
                  }
                }}
                onFocus={() => {
                  setIsSearchFocused(true);
                  signalSearchIntent();
                }}
                onBlur={() => setIsSearchFocused(false)}
                placeholder="Search notes..."
                aria-label="Search notes"
                className="flex-1 w-0 bg-transparent border-none outline-none text-sm min-w-0"
                style={{
                  fontFamily: 'var(--font-ui)',
                  color: 'var(--color-text-primary)',
                }}
              />
              {searchQuery ? (
                <button type="button"
                  onClick={() => onSearchChange('')}
                  className="size-5 rounded-full flex items-center justify-center transition-colors duration-200 shrink-0"
                  style={{
                    background: 'var(--color-bg-tertiary)',
                    color: 'var(--color-text-secondary)',
                  }}
                  aria-label="Clear search"
                >
                  <svg className="size-3" fill="none" stroke="currentColor" viewBox="0 0 24 24">
                    <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M6 18L18 6M6 6l12 12" />
                  </svg>
                </button>
              ) : (
                <span
                  className="hidden sm:inline text-xs px-1.5 py-0.5 rounded shrink-0"
                  style={{
                    background: 'var(--color-bg-tertiary)',
                    color: 'var(--color-text-secondary)',
                    fontFamily: 'var(--font-ui)',
                  }}
                >
                  {searchShortcutHint}
                </span>
              )}
            </div>

          </div>
        </div>
      }
      rightActions={
        <div className="flex items-center gap-2">
        {showKeepCta && (
          // Accent as text, not a CTA: "New note" stays the one filled button
          // (DESIGN.md, Button and accent taxonomy). Shown only once the ribbon is
          // dismissed, so one invitation shows at a time. Hidden below 768px: it does
          // not fit beside Sign in there, so the line under the tag row carries it.
          <button
            type="button"
            onClick={onKeep}
            aria-label="Create an account to keep your notes"
            data-testid="demo-keep-cta"
            className="
              hidden md:inline-block
              px-2 py-2
              shrink-0
              text-sm font-medium whitespace-nowrap
              underline decoration-1 underline-offset-4
              decoration-[var(--color-accent-muted)]
              hover:decoration-[var(--color-accent)]
              transition-colors duration-200
              focus:outline-none
              focus-visible:ring-2
              focus-visible:ring-[var(--color-accent)]
              rounded-[var(--radius-button)]
            "
            style={{
              background: 'none',
              border: 'none',
              color: 'var(--color-accent-text)',
              fontFamily: 'var(--font-ui)',
            }}
          >
            Create an account
          </button>
        )}
        <button type="button"
          onClick={onNewNote}
          className="
            p-2 sm:px-4 sm:py-2
            rounded-[var(--radius-button)]
            flex items-center gap-2
            transition-all duration-300
            focus:outline-none
            focus:ring-2
            focus:ring-[var(--color-accent)]
            focus:ring-offset-2
            shrink-0
            touch-press
          "
          style={{
            background: 'var(--color-cta-bg)',
            color: 'var(--color-cta-text)',
            boxShadow: 'none',
            fontFamily: 'var(--font-ui)',
          }}
          onMouseEnter={(e) => {
            e.currentTarget.style.background = 'var(--color-cta-bg-hover)';
          }}
          onMouseLeave={(e) => {
            e.currentTarget.style.background = 'var(--color-cta-bg)';
          }}
          aria-label="New note"
        >
          <svg className="size-5 sm:w-4 sm:h-4" fill="none" stroke="currentColor" viewBox="0 0 24 24">
            <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M12 4v16m8-8H4" />
          </svg>
          <span className="hidden sm:inline text-sm font-medium">New note</span>
        </button>
        </div>
      }
    />
  );
}
