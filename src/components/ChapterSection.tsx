import { GestureHint } from './GestureHint';
import { useState, useEffect, useRef, useMemo, memo } from 'react';
import Masonry from 'react-masonry-css';
import type { Note, NoteDeleteHandler } from '../types';
import type { LibrarySectionKey } from '../utils/temporalGrouping';
import { WATERLINE_TEXT } from '../utils/temporalGrouping';
import { NoteCard } from './NoteCard';
import { SwipeableNoteCard } from './SwipeableNoteCard';
import { LockedNoteCard } from './LockedNoteCard';
import { NoteRow } from './NoteRow';
import { useTouchCapable } from '../hooks/useMobileDetect';
import { noteFirstLine } from '../utils/noteFirstLine';
import type { LibraryView } from '../utils/libraryView';

const INITIAL_CARD_COUNT = 6;
const BATCH_SIZE = 6;
// A row is about a fifth of a card's height, so a list starts and grows in larger
// steps to fill the same screen.
const INITIAL_ROW_COUNT = 20;
const ROW_BATCH_SIZE = 20;
const CARD_STAGGER_STEP_SECONDS = 0.03;
const CARD_STAGGER_CAP_SECONDS = 0.3;

/** True when more than half of the longer list is in both. */
function sharesMostIds(before: readonly string[], after: readonly string[]): boolean {
  const known = new Set(before);
  const shared = after.filter((id) => known.has(id)).length;
  return shared * 2 > Math.max(before.length, after.length);
}

interface ChapterSectionProps {
  chapterKey: LibrarySectionKey;
  label: string;
  notes: Note[];
  defaultExpanded: boolean;
  isPinned?: boolean;
  onNoteClick: (id: string) => void;
  /** Re-read the library so a note that failed to decrypt can be tried again. */
  onRetryLockedNote: () => void;
  onNoteDelete: NoteDeleteHandler;
  onTogglePin: (id: string, pinned: boolean) => void;
  isCompact?: boolean;
  searchQuery?: string;
  searchMatchTerms?: ReadonlyMap<string, readonly string[]>;
  isSearching?: boolean;
  animateEntrance?: boolean;
  showGestureHint?: boolean;
  focusedNoteId?: string | null;
  /** Cards (the default) or one line per note. Display only. */
  view?: LibraryView;
  /** Names the grouping and sort. A change starts the chapter from its first step again. */
  arrangementKey?: string;
}

// Visual treatment based on chapter age (subtle opacity reduction for older notes)
const CHAPTER_OPACITY: Record<LibrarySectionKey, number> = {
  search: 1.0,
  pinned: 1.0,
  thisWeek: 1.0,
  lastWeek: 0.95,
  thisMonth: 0.90,
  earlier: 0.90,
  archive: 0.90,
};

export const ChapterSection = memo(function ChapterSection({
  chapterKey,
  label,
  notes,
  defaultExpanded,
  isPinned = false,
  onNoteClick,
  onRetryLockedNote,
  onNoteDelete,
  onTogglePin,
  isCompact = false,
  searchQuery,
  searchMatchTerms,
  isSearching = false,
  animateEntrance = true,
  showGestureHint = false,
  focusedNoteId,
  view = 'cards',
  arrangementKey,
}: ChapterSectionProps) {
  const isList = view === 'list';
  const initialCount = isList ? INITIAL_ROW_COUNT : INITIAL_CARD_COUNT;
  const batchSize = isList ? ROW_BATCH_SIZE : BATCH_SIZE;
  // Detect touch capability for swipe gestures
  const isTouchDevice = useTouchCapable();

  // Pinned section is always expanded, others follow defaultExpanded
  const [isExpanded, setIsExpanded] = useState(isPinned ? true : defaultExpanded);
  const [prevDefaultExpanded, setPrevDefaultExpanded] = useState(defaultExpanded);

  // Sync with defaultExpanded when it changes (except for pinned)
  if (defaultExpanded !== prevDefaultExpanded) {
    setPrevDefaultExpanded(defaultExpanded);
    if (!isPinned) {
      setIsExpanded(defaultExpanded);
    }
  }

  // --- Progressive rendering ---
  const [visibleCount, setVisibleCount] = useState(initialCount);
  const sentinelRef = useRef<HTMLDivElement>(null);
  const readyRef = useRef(false);

  // Fingerprint: detect when the note set meaningfully changes (memoized to avoid rebuilding on unrelated renders)
  const noteIds = useMemo(() => notes.map(n => n.id), [notes]);
  const fingerprint = useMemo(() => noteIds.join(','), [noteIds]);

  // A replaced list (another sort, a search starting or ending, a filter) starts again
  // from the first step. A note arriving, leaving or moving keeps what is loaded, and
  // with it the reader's place (derive-from-props pattern).
  const [prevList, setPrevList] = useState({ noteIds, fingerprint, arrangementKey, isSearching });
  const isSameSource = arrangementKey === prevList.arrangementKey && isSearching === prevList.isSearching;
  if (fingerprint !== prevList.fingerprint || !isSameSource) {
    setPrevList({ noteIds, fingerprint, arrangementKey, isSearching });
    const isSameList = isSameSource && sharesMostIds(prevList.noteIds, noteIds);
    // Notes that arrived push the loaded ones down, so make room for them, up to one step.
    const arrived = Math.min(Math.max(0, noteIds.length - prevList.noteIds.length), batchSize);
    setVisibleCount(isSameList
      ? Math.max(initialCount, Math.min(visibleCount + arrived, noteIds.length))
      : initialCount);
  }

  // Switching to the list never shows fewer notes than the cards did, so the reader
  // keeps their place; it only fills up to the list's first step.
  if (isList && visibleCount < INITIAL_ROW_COUNT) {
    setVisibleCount(INITIAL_ROW_COUNT);
  }

  // Determine if this section should be collapsible
  const isCollapsible = !isPinned && notes.length >= 20;

  // Force-expand during search so matches in collapsed chapters are visible
  const effectiveExpanded = isSearching
    ? true
    : isCollapsible
      ? isExpanded
      : true;

  const displayNotes = isSearching ? notes : notes.slice(0, visibleCount);
  const hasMore = !isSearching && visibleCount < notes.length;
  const remainingCount = Math.max(0, notes.length - visibleCount);
  const focusedNoteIndex = focusedNoteId
    ? notes.findIndex((note) => note.id === focusedNoteId)
    : -1;

  // Keyboard selection is allowed to cross collapsed and progressively-rendered
  // chapters. Reveal the target before its card receives roving focus.
  useEffect(() => {
    if (focusedNoteIndex === -1) return;

    if (isCollapsible && !isPinned && !isSearching) {
      setIsExpanded(true);
    }
    if (!isSearching && focusedNoteIndex >= visibleCount) {
      setVisibleCount((count) => Math.min(notes.length, Math.max(count, focusedNoteIndex + batchSize)));
    }
  }, [focusedNoteIndex, isCollapsible, isPinned, isSearching, notes.length, visibleCount, batchSize]);

  // Count-aware masonry: when a chapter holds fewer cards than the viewport's
  // column count, cap the columns to the card count and centre the group so a
  // lone card isn't stranded at column 1 of a wide, empty band. At 3+ cards the
  // full-width 3/2/1 grid is preserved. Widths track the app-true card width
  // (~440px) plus the 20px masonry gutter.
  // Pinned notes are ordinary cards in the same grid as every other chapter.
  const cardCount = displayNotes.length;
  const lowCountMaxWidth = cardCount === 1 ? '480px' : cardCount === 2 ? '960px' : undefined;
  const masonryBreakpoints = {
    default: Math.min(3, cardCount) || 1,
    1100: Math.min(2, cardCount) || 1,
    700: 1,
  };

  // IntersectionObserver for progressive loading
  useEffect(() => {
    if (!sentinelRef.current || isSearching) return;

    readyRef.current = false;
    const sentinel = sentinelRef.current;

    const totalNotes = notes.length;
    let rafId: number | undefined;

    // Drain loop: check if sentinel is still visible after each batch
    const drainCheck = () => {
      if (!sentinel) return;
      const rect = sentinel.getBoundingClientRect();
      const inViewport = rect.top < window.innerHeight + 200;
      if (inViewport) {
        setVisibleCount(prev => {
          const next = Math.min(prev + batchSize, totalNotes);
          if (next > prev) {
            rafId = requestAnimationFrame(drainCheck);
          }
          return next;
        });
      }
    };

    const observer = new IntersectionObserver(
      (entries) => {
        if (!readyRef.current) return;
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            setVisibleCount(prev => Math.min(prev + batchSize, totalNotes));
            rafId = requestAnimationFrame(drainCheck);
          }
        });
      },
      { rootMargin: '200px' }
    );

    observer.observe(sentinel);

    const timer = setTimeout(() => {
      readyRef.current = true;
      drainCheck();
    }, 100);

    return () => {
      observer.disconnect();
      clearTimeout(timer);
      if (rafId) cancelAnimationFrame(rafId);
    };
  }, [isSearching, notes.length, fingerprint, effectiveExpanded, batchSize]);

  const opacity = CHAPTER_OPACITY[chapterKey];
  const shouldAnimateEntrance = animateEntrance && !isSearching;

  // First 3 note titles for the collapsed preview. An untitled note shows its
  // first line, as its card does.
  const showsCollapsedPreview = isCollapsible && !effectiveExpanded;
  const previewTitles = useMemo(
    () => showsCollapsedPreview
      ? notes
        .slice(0, 3)
        .map((n) => n.title || noteFirstLine(n.content) || 'Untitled')
        .join(' · ')
      : '',
    [notes, showsCollapsedPreview]
  );

  const isHeaderInteractive = isCollapsible && !isSearching;
  const toggleExpanded = () => setIsExpanded((expanded) => !expanded);
  const headerContent = (
    <>
      <div className="flex items-center gap-2 shrink-0">
        {isHeaderInteractive && (
          <svg
            className={`
              size-3
              transition-transform duration-200
              ${isExpanded ? 'rotate-0' : '-rotate-90'}
            `}
            fill="none"
            stroke="currentColor"
            viewBox="0 0 24 24"
            style={{ color: 'var(--color-text-tertiary)' }}
          >
            <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M19 9l-7 7-7-7" />
          </svg>
        )}

        <span
          className="text-base font-medium"
          style={{
            fontFamily: 'var(--font-display)',
            color: 'var(--color-text-primary)',
          }}
        >
          {label}
        </span>
      </div>

      <div
        className="flex-1 mx-3 border-b border-dashed"
        style={{ borderColor: 'var(--glass-border)' }}
      />

      <span
        className="text-sm shrink-0"
        style={{
          fontFamily: 'var(--font-ui)',
          color: 'var(--color-text-tertiary)',
        }}
      >
        {notes.length} {notes.length === 1 ? 'note' : 'notes'}
      </span>
    </>
  );

  return (
    <section
      id={`chapter-${chapterKey}`}
      className="mb-0"
      aria-label={`${label} - ${notes.length} ${notes.length === 1 ? 'note' : 'notes'}`}
      style={isPinned ? {
        marginBottom: '0.75rem',
        padding: '0.25rem 0',
      } : undefined}
    >
      {/* Whisper Header */}
      {isHeaderInteractive ? (
        <button
          type="button"
          className="
            relative z-10
            flex w-[calc(100%-1rem)] items-center text-left
            px-6 md:px-12
            py-1
            cursor-pointer hover:bg-[var(--color-bg-secondary)] transition-colors duration-200
          "
          style={{
            borderLeft: '2px solid var(--color-accent-muted)',
            marginLeft: '1rem',
            paddingLeft: 'calc(1.5rem - 2px)',
          }}
          onClick={toggleExpanded}
          aria-expanded={effectiveExpanded}
          aria-controls={`chapter-content-${chapterKey}`}
        >
          {headerContent}
        </button>
      ) : (
        <div
          className="
            relative z-10
            flex w-[calc(100%-1rem)] items-center
            px-6 md:px-12
            py-1
          "
          style={{
            borderLeft: '2px solid var(--color-accent-muted)',
            marginLeft: '1rem',
            paddingLeft: 'calc(1.5rem - 2px)',
          }}
        >
          {headerContent}
        </div>
      )}

      {/* Collapsed Preview (only for collapsible sections when not searching) */}
      {showsCollapsedPreview && previewTitles && (
        <div
          className="px-6 md:px-12 pb-2"
          style={{
            fontFamily: 'var(--font-note)',
            color: 'var(--color-text-tertiary)',
            fontSize: '0.75rem',
            opacity: 0.7,
          }}
        >
          {previewTitles}
          {notes.length > 3 && ' ...'}
        </div>
      )}

      {/* Expanded Content */}
      {effectiveExpanded && (
        <div
          id={`chapter-content-${chapterKey}`}
          style={{ opacity }}
        >
          {isList ? (
            <div className="px-6 md:px-12 pt-1" data-testid="note-list">
              {displayNotes.map((note, index) => (
                <div
                  key={note.id}
                  className={shouldAnimateEntrance ? 'note-card-entrance' : undefined}
                  style={
                    shouldAnimateEntrance
                      ? {
                          animationDelay: `${Math.min(index * CARD_STAGGER_STEP_SECONDS, CARD_STAGGER_CAP_SECONDS)}s`,
                        }
                      : undefined
                  }
                >
                  {note.decryptionFailed ? (
                    // Locked: nothing to open, as in the card view.
                    <LockedNoteCard note={note} onRetry={onRetryLockedNote} isRow />
                  ) : (
                    // No swipe on a row: on touch its pin button is always shown.
                    <NoteRow
                      note={note}
                      onClick={onNoteClick}
                      onDelete={onNoteDelete}
                      onTogglePin={onTogglePin}
                      searchQuery={isSearching ? searchQuery : undefined}
                      searchMatchTerms={searchMatchTerms?.get(note.id)}
                      isFocused={note.id === focusedNoteId}
                    />
                  )}
                </div>
              ))}
            </div>
          ) : (
            <div className="px-6 md:px-12">
              <div
                style={
                  lowCountMaxWidth
                    ? { maxWidth: lowCountMaxWidth, marginInline: 'auto' }
                    : undefined
                }
              >
                <Masonry
                  breakpointCols={masonryBreakpoints}
                  className="masonry-grid"
                  columnClassName="masonry-grid-column"
                >
                  {displayNotes.map((note, index) => (
                    <div
                      key={note.id}
                      className={shouldAnimateEntrance ? 'note-card-entrance' : undefined}
                      style={
                        shouldAnimateEntrance
                          ? {
                              animationDelay: `${Math.min(index * CARD_STAGGER_STEP_SECONDS, CARD_STAGGER_CAP_SECONDS)}s`,
                            }
                          : undefined
                      }
                    >
                      {note.decryptionFailed ? (
                        // A note whose ciphertext would not open. It has no title, no
                        // preview and nothing to open, so it does not get a note card —
                        // opening it would show a blank editor over an empty draft.
                        <LockedNoteCard
                          note={note}
                          onRetry={onRetryLockedNote}
                          isCompact={isCompact}
                        />
                      ) : isTouchDevice ? (
                        <SwipeableNoteCard
                          note={note}
                          onClick={onNoteClick}
                          onDelete={onNoteDelete}
                          onTogglePin={onTogglePin}
                          isCompact={isCompact}
                          // Phone cards drop the pin button; the Pinned chapter keeps it to unpin.
                          keepPin={isPinned}
                          searchQuery={isSearching ? searchQuery : undefined}
                          searchMatchTerms={searchMatchTerms?.get(note.id)}
                          isFocused={note.id === focusedNoteId}
                        />
                      ) : (
                        <NoteCard
                          note={note}
                          onClick={onNoteClick}
                          onDelete={onNoteDelete}
                          onTogglePin={onTogglePin}
                          isCompact={isCompact}
                          // Phone cards drop the pin button; the Pinned chapter keeps it to unpin.
                          keepPin={isPinned}
                          searchQuery={isSearching ? searchQuery : undefined}
                          searchMatchTerms={searchMatchTerms?.get(note.id)}
                          isFocused={note.id === focusedNoteId}
                        />
          )}
                    {showGestureHint && index === 0 && <GestureHint />}
                  </div>
                ))}
              </Masonry>
            </div>
          </div>
          )}

          {/* Sentinel for IntersectionObserver */}
          {hasMore && <div ref={sentinelRef} style={{ height: 1 }} />}

          {/* Waterline */}
          {hasMore && (
            <div className="waterline">
              <p className="waterline-text">
                {WATERLINE_TEXT[chapterKey](remainingCount)}
              </p>
            </div>
          )}
        </div>
      )}
    </section>
  );
}, (prev, next) => {
  const focusChangedInThisChapter = prev.focusedNoteId !== next.focusedNoteId && (
    prev.notes.some((note) => note.id === prev.focusedNoteId || note.id === next.focusedNoteId)
  );

  return !focusChangedInThisChapter &&
  prev.notes === next.notes &&
  prev.chapterKey === next.chapterKey &&
  prev.label === next.label &&
  prev.defaultExpanded === next.defaultExpanded &&
  prev.isPinned === next.isPinned &&
  prev.isCompact === next.isCompact &&
  prev.searchQuery === next.searchQuery &&
  prev.searchMatchTerms === next.searchMatchTerms &&
  prev.isSearching === next.isSearching &&
  prev.animateEntrance === next.animateEntrance &&
  prev.showGestureHint === next.showGestureHint &&
  prev.view === next.view &&
  prev.arrangementKey === next.arrangementKey &&
  prev.onNoteClick === next.onNoteClick &&
  prev.onRetryLockedNote === next.onRetryLockedNote &&
  prev.onNoteDelete === next.onNoteDelete &&
  prev.onTogglePin === next.onTogglePin;
});
