import type { RefObject } from 'react';
import { useMemo, useState, useEffect, useCallback, useRef } from 'react';
import { flushSync } from 'react-dom';
import type { Note, NoteDeleteHandler } from '../types';
import { ChapterSection } from './ChapterSection';
import { LibraryArrangeBar } from './LibraryArrangeBar';
import { ChapterNav } from './ChapterNav';
import { LogoMark } from './LogoMark';
import { TimeRibbon } from './TimeRibbon';
import { PullToRefresh } from './PullToRefresh';
import { useTouchCapable, useMobileDetect } from '../hooks/useMobileDetect';
import { scheduleGestureRuntimeAfterPaint } from '../utils/gestureRuntime';
import { finishSwipeHint, markSwipeHintShown, shouldShowSwipeHint } from '../utils/swipeHint';
import { hasLibraryPaintedInSession, markLibraryPaintedInSession } from '../utils/libraryEntrance';
import {
  groupNotesByChapter,
  startsOpen,
  DEFAULT_ARRANGEMENT,
  type ChapterArrangement,
  type ChapterBasis,
  type ChapterKey,
  type LibrarySectionKey,
  type NoteSortKey,
} from '../utils/temporalGrouping';
import { getChapterChoices, rememberChapterChoice } from '../utils/openChapters';
import { scrollRegionProps } from '../routing';
import { DEFAULT_LIBRARY_VIEW, type LibraryView } from '../utils/libraryView';

/** A locked card without a retry wired up simply does nothing on click. */
const noop = () => undefined;

// Mobile breakpoint matching masonry grid (< 700px)
const COMPACT_VIEWPORT_QUERY = '(max-width: 699px)';

interface ChapteredLibraryProps {
  footerRef?: RefObject<HTMLElement | null>;
  notes: Note[];
  onNoteClick: (id: string) => void;
  /** Re-read the library so a note that failed to decrypt can be tried again. */
  onRetryLockedNote?: () => void;
  onNoteDelete: NoteDeleteHandler;
  onTogglePin: (id: string, pinned: boolean) => void;
  onNewNote?: () => void;
  onRefresh?: () => Promise<void>;
  searchQuery?: string;
  isSearching?: boolean;
  /** Empties the search box and returns focus to it. Offered when a search finds nothing. */
  onClearSearch?: () => void;
  /** Names of the tags the library is filtered to, if any. */
  filterTagNames?: readonly string[];
  /** Removes the tag filter and keeps the query. Offered when a filtered search finds nothing. */
  onSearchAllNotes?: () => void;
  isRankedSearch?: boolean;
  searchMatchTerms?: ReadonlyMap<string, readonly string[]>;
  isLoading?: boolean;
  focusedNoteId?: string | null;
  /** How chapters are grouped and ordered. Defaults to the long-standing behaviour. */
  arrangement?: ChapterArrangement;
  /** Supply both handlers to offer the reader the arrangement controls. */
  onBasisChange?: (basis: ChapterBasis) => void;
  onSortChange?: (sort: NoteSortKey) => void;
  /** Cards (the default) or one line per note. */
  view?: LibraryView;
  /** Supply to offer the reader the View choice. */
  onViewChange?: (view: LibraryView) => void;
}

// Accent as text, not a filled button: the empty search offers ways back, not a
// primary action (DESIGN.md, Button and accent taxonomy).
const EMPTY_SEARCH_ACTION_CLASSES = `
  px-2 py-2
  text-sm font-medium
  underline decoration-1 underline-offset-4
  decoration-[var(--color-accent-muted)]
  hover:decoration-[var(--color-accent)]
  transition-colors duration-200
  focus:outline-none
  focus-visible:ring-2
  focus-visible:ring-[var(--color-accent)]
  rounded-[var(--radius-button)]
`;
const EMPTY_SEARCH_ACTION_STYLE = {
  background: 'none',
  border: 'none',
  color: 'var(--color-accent-text)',
  fontFamily: 'var(--font-ui)',
} as const;

/** "Journal", "Journal and Ideas", "Journal, Ideas and Reading". */
function formatTagList(names: readonly string[]): string {
  if (names.length <= 1) return names[0] ?? '';
  return `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}`;
}

type EmptyState = 'loading' | 'search-empty' | 'library-empty' | null;

function emptyStateOf(noteCount: number, isSearching: boolean, isLoading: boolean): EmptyState {
  if (noteCount > 0) return null;
  if (isLoading) return 'loading';
  return isSearching ? 'search-empty' : 'library-empty';
}

const EMPTY_STATE_ANNOUNCEMENTS: Record<'search-empty' | 'library-empty', string> = {
  'search-empty': 'No matching notes.',
  'library-empty': 'Your notes await.',
};

/** How long the result count must hold still before it is announced. */
const COUNT_SETTLE_MS = 500;

function countAnnouncement(count: number): string {
  return count === 1 ? '1 note matches' : `${count} notes match`;
}

/**
 * A polite live region that stays mounted across every library state, so a
 * search that empties the list is announced. The state reached on first load
 * is the baseline and is never announced: the reader did not cause it.
 *
 * A search with results announces its count once the query and count have held
 * still for COUNT_SETTLE_MS, so typing does not announce every keystroke.
 */
function LibraryEmptyAnnouncer({ noteCount, isSearching, isLoading, searchQuery }: {
  noteCount: number;
  isSearching: boolean;
  isLoading: boolean;
  searchQuery: string;
}) {
  const state = emptyStateOf(noteCount, isSearching, isLoading);
  const baselineSeen = useRef(false);
  const [announcement, setAnnouncement] = useState({ text: '', id: 0 });
  const announce = useCallback((text: string) => {
    setAnnouncement((prev) => ({ text, id: prev.id + 1 }));
  }, []);

  useEffect(() => {
    if (state === 'loading') return;
    if (!baselineSeen.current) {
      baselineSeen.current = true;
      return;
    }
    announce(state ? EMPTY_STATE_ANNOUNCEMENTS[state] : '');
  }, [state, announce]);

  // Query plus count. The first render's key is the baseline, so a remount on
  // returning from a note does not repeat what was already said.
  const countKey = isSearching && noteCount > 0 ? `${searchQuery.trim()}\u0000${noteCount}` : null;
  const lastCountKey = useRef(countKey);

  useEffect(() => {
    if (countKey === null) {
      // Cleared or empty. A later search with results is new again.
      lastCountKey.current = null;
      return;
    }
    if (countKey === lastCountKey.current) return;
    const timer = window.setTimeout(() => {
      lastCountKey.current = countKey;
      announce(countAnnouncement(noteCount));
    }, COUNT_SETTLE_MS);
    return () => window.clearTimeout(timer);
  }, [countKey, noteCount, announce]);

  return (
    <output aria-live="polite" className="sr-only" data-testid="library-announcer">
      {/* A fresh node per announcement, so the same words for a new query are heard. */}
      {announcement.text && <span key={announcement.id}>{announcement.text}</span>}
    </output>
  );
}

export function ChapteredLibrary(props: ChapteredLibraryProps) {
  return (
    <>
      <LibraryEmptyAnnouncer
        noteCount={props.notes.length}
        isSearching={props.isSearching ?? false}
        isLoading={props.isLoading ?? false}
        searchQuery={props.searchQuery ?? ''}
      />
      <ChapteredLibraryView {...props} />
    </>
  );
}

function ChapteredLibraryView({
  footerRef,
  notes,
  onNoteClick,
  onRetryLockedNote,
  onNoteDelete,
  onTogglePin,
  onNewNote,
  onRefresh,
  searchQuery,
  isSearching = false,
  onClearSearch,
  filterTagNames,
  onSearchAllNotes,
  isRankedSearch = false,
  searchMatchTerms,
  isLoading = false,
  focusedNoteId,
  arrangement = DEFAULT_ARRANGEMENT,
  onBasisChange,
  onSortChange,
  view = DEFAULT_LIBRARY_VIEW,
  onViewChange,
}: ChapteredLibraryProps) {
  // Auto-detect compact mode via matchMedia (avoids resize churn when mobile browser chrome hides)
  const [isCompact, setIsCompact] = useState(() => {
    if (typeof window === 'undefined' || typeof window.matchMedia !== 'function') {
      return false;
    }
    return window.matchMedia(COMPACT_VIEWPORT_QUERY).matches;
  });

  useEffect(() => {
    if (typeof window === 'undefined' || typeof window.matchMedia !== 'function') {
      return;
    }
    const mediaQuery = window.matchMedia(COMPACT_VIEWPORT_QUERY);
    const handleChange = (event: MediaQueryListEvent) => {
      setIsCompact(event.matches);
    };

    if (typeof mediaQuery.addEventListener === 'function') {
      mediaQuery.addEventListener('change', handleChange);
      return () => mediaQuery.removeEventListener('change', handleChange);
    }
    if (typeof mediaQuery.addListener === 'function') {
      mediaQuery.addListener(handleChange);
      return () => {
        if (typeof mediaQuery.removeListener === 'function') {
          mediaQuery.removeListener(handleChange);
        }
      };
    }
  }, []);

  // Entrance stagger runs only on the first library load of the session, never on
  // back-navigation (remount) or search results.
  const [allowEntranceStagger, setAllowEntranceStagger] = useState(
    () => !hasLibraryPaintedInSession() && !isSearching
  );

  useEffect(() => {
    if (!isLoading && notes.length > 0) {
      markLibraryPaintedInSession();
    }
  }, [isLoading, notes.length]);

  useEffect(() => {
    if (isSearching && allowEntranceStagger) {
      setAllowEntranceStagger(false);
    }
  }, [isSearching, allowEntranceStagger]);

  // Switching between cards and list is not a first load: the new rows or cards
  // appear in place, without the entrance stagger.
  const [prevView, setPrevView] = useState(view);
  if (view !== prevView) {
    setPrevView(view);
    if (allowEntranceStagger) setAllowEntranceStagger(false);
  }

  const animateEntrance = allowEntranceStagger && !isSearching;

  // Defer @react-spring and @use-gesture until after the library paints, on every device (A1c).
  useEffect(() => {
    if (isLoading && notes.length === 0) return;
    return scheduleGestureRuntimeAfterPaint();
  }, [isLoading, notes.length]);

  // Detect touch capability for pull-to-refresh
  const isTouchDevice = useTouchCapable();

  // The swipe hint: phones, in cards, for a few visits, until the reader pins a note.
  const isMobile = useMobileDetect();
  const hasPinnedNote = notes.some((note) => note.pinned);
  const [swipeHintDue, setSwipeHintDue] = useState(shouldShowSwipeHint);
  if (swipeHintDue && hasPinnedNote) setSwipeHintDue(false);
  const showSwipeHint =
    swipeHintDue && isMobile && !isSearching && view === 'cards' && !isLoading && notes.length > 0;
  useEffect(() => {
    if (hasPinnedNote) finishSwipeHint();
    else if (showSwipeHint) markSwipeHintShown();
  }, [hasPinnedNote, showSwipeHint]);

  // Search ranking is global, so search results stay in one section. Chronological
  // chapters would otherwise reorder a high-ranking older result below a newer one.
  const chapters = useMemo(() => {
    if (isRankedSearch) {
      return [{ key: 'search' as const, label: 'Search results', notes }];
    }
    return groupNotesByChapter(notes, arrangement);
  }, [notes, arrangement, isRankedSearch]);

  // What the reader opened or closed wins over how a chapter starts.
  const [chapterChoices, setChapterChoices] = useState(getChapterChoices);
  const handleExpandedChange = useCallback((key: LibrarySectionKey, open: boolean) => {
    setChapterChoices(rememberChapterChoice(key, open));
  }, []);

  // Track current chapter for navigation
  const [currentChapter, setCurrentChapter] = useState<LibrarySectionKey | null>(
    chapters.length > 0 ? chapters[0].key : null
  );

  // Intersection Observer for scroll detection
  useEffect(() => {
    if (chapters.length === 0) return;

    // Use a single observer for all chapters to improve performance
    // Bolt: Optimized from N observers to 1 observer
    // Closed months are one line each, so many chapters show at once. The current one is
    // the topmost in view.
    const inView = new Set<string>();
    const observer = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) inView.add(entry.target.id);
          else inView.delete(entry.target.id);
        });
        const topmost = chapters.find((chapter) => inView.has(`chapter-${chapter.key}`));
        if (topmost) setCurrentChapter(topmost.key);
      },
      {
        threshold: [0.1, 0.3, 0.5],
        rootMargin: '-80px 0px -20% 0px',
      }
    );

    chapters.forEach((chapter) => {
      const element = document.getElementById(`chapter-${chapter.key}`);
      if (element) {
        observer.observe(element);
      }
    });

    return () => {
      observer.disconnect();
    };
  }, [chapters]);

  // Smooth scroll to chapter, opening it: a jump to a closed month is a wish to read it.
  // A month draws its first cards at once and the rest a moment later, and a scroll aimed
  // before then stops short of a month near the end. So aim again each time it grows, for
  // a second, unless the reader moves first.
  const stopJumpRef = useRef<(() => void) | null>(null);
  useEffect(() => () => stopJumpRef.current?.(), []);
  const scrollToChapter = useCallback((key: ChapterKey) => {
    stopJumpRef.current?.();
    flushSync(() => handleExpandedChange(key, true));
    const element = document.getElementById(`chapter-${key}`);
    if (!element) return;
    const aim = () => element.scrollIntoView({ behavior: 'smooth', block: 'start' });
    aim();

    const growth = new ResizeObserver(aim);
    growth.observe(element);
    const moves = ['wheel', 'touchstart', 'pointerdown', 'keydown'] as const;
    const stop = () => {
      growth.disconnect();
      clearTimeout(timer);
      moves.forEach((move) => window.removeEventListener(move, stop));
      stopJumpRef.current = null;
    };
    const timer = setTimeout(stop, 1000);
    moves.forEach((move) => window.addEventListener(move, stop, { passive: true }));
    stopJumpRef.current = stop;
  }, [handleExpandedChange]);

  // Navigation chapters (for ChapterNav and TimeRibbon)
  const navChapters = useMemo(() => {
    if (isRankedSearch) return [];
    return chapters.map((c) => ({ key: c.key as ChapterKey, label: c.label }));
  }, [chapters, isRankedSearch]);

  if (isLoading && notes.length === 0) {
    return (
      <main
        className="flex-1 overflow-y-auto pb-[calc(8rem+env(safe-area-inset-bottom))] relative"
        style={{ scrollbarWidth: 'none' }}
        data-testid="library-view"
        aria-busy="true"
        {...scrollRegionProps}
      />
    );
  }

  // Search-active empty state. Distinct from the empty library below: the notes are
  // there, the search is what hides them, so it offers the way back.
  if (notes.length === 0 && isSearching) {
    const scope = filterTagNames && filterTagNames.length > 0 && onSearchAllNotes
      ? formatTagList(filterTagNames)
      : null;
    return (
      <div className="flex-1 flex items-center justify-center p-8" data-testid="search-empty">
        <div className="text-center">
          <h2
            className="text-2xl mb-3"
            style={{
              fontFamily: 'var(--font-display)',
              color: 'var(--color-text-primary)',
              fontWeight: 400,
              letterSpacing: '-0.01em',
            }}
          >
            No matching notes
          </h2>
          {scope && (
            <p
              className="text-base mb-4"
              style={{
                fontFamily: 'var(--font-ui)',
                color: 'var(--color-text-secondary)',
                lineHeight: 1.6,
              }}
            >
              Nothing in {scope} matches “{searchQuery?.trim()}”.
            </p>
          )}
          <div className="flex flex-wrap items-center justify-center gap-x-6 gap-y-2">
            {onClearSearch && (
              <button type="button" onClick={onClearSearch} className={EMPTY_SEARCH_ACTION_CLASSES} style={EMPTY_SEARCH_ACTION_STYLE}>
                Clear search
              </button>
            )}
            {scope && (
              <button type="button" onClick={onSearchAllNotes} className={EMPTY_SEARCH_ACTION_CLASSES} style={EMPTY_SEARCH_ACTION_STYLE}>
                Search all notes
              </button>
            )}
          </div>
        </div>
      </div>
    );
  }

  // Empty state (no notes at all)
  if (notes.length === 0) {
    return (
      <div className="flex-1 flex items-center justify-center p-8">
        <div className="text-center">
            <>
              {/* The mark, decorative: the heading below names the state. */}
              <LogoMark size={64} className="mx-auto mb-6" />
              <p
                className="text-2xl mb-3"
                style={{
                  fontFamily: 'var(--font-display)',
                  color: 'var(--color-text-primary)',
                  fontWeight: 400,
                  letterSpacing: '-0.01em',
                }}
              >
                Your notes await
              </p>
              <p
                className="text-base mb-8"
                style={{
                  fontFamily: 'var(--font-ui)',
                  color: 'var(--color-text-tertiary)',
                  lineHeight: 1.6,
                }}
              >
                Write a note to get started.
              </p>
              {onNewNote && (
                <button type="button"
                  onClick={onNewNote}
                  className="px-6 py-3 font-medium transition-[background-color,transform] duration-300 mb-4 touch-press focus-ring"
                  style={{
                    fontFamily: 'var(--font-ui)',
                    background: 'var(--color-cta-bg)',
                    color: 'var(--color-cta-text)',
                    borderRadius: 'var(--radius-button)',
                    boxShadow: 'none',
                  }}
                  onMouseEnter={(e) => {
                    e.currentTarget.style.background = 'var(--color-cta-bg-hover)';
                    e.currentTarget.style.boxShadow = 'none';
                  }}
                  onMouseLeave={(e) => {
                    e.currentTarget.style.background = 'var(--color-cta-bg)';
                    e.currentTarget.style.boxShadow = 'none';
                  }}
                >
                  Create your first note
                </button>
              )}
              <p
                className="text-xs"
                style={{
                  fontFamily: 'var(--font-ui)',
                  color: 'var(--color-text-tertiary)',
                }}
              >
                or press{' '}
                <kbd
                  className="px-1.5 py-0.5 rounded text-xs"
                  style={{
                    background: 'var(--color-bg-secondary)',
                    border: '1px solid var(--glass-border)',
                  }}
                >
                  {navigator.platform.includes('Mac') ? '⌘' : 'Ctrl'}
                </kbd>
                {' + '}
                <kbd
                  className="px-1.5 py-0.5 rounded text-xs"
                  style={{
                    background: 'var(--color-bg-secondary)',
                    border: '1px solid var(--glass-border)',
                  }}
                >
                  N
                </kbd>
              </p>
            </>
        </div>
      </div>
    );
  }

  // Library content (rendered inside or outside PullToRefresh based on device)
  const libraryContent = (
    <main
      className="flex-1 overflow-y-auto pb-[calc(8rem+env(safe-area-inset-bottom))] relative"
      style={{ scrollbarWidth: 'none' }}
      data-testid="library-view"
      {...scrollRegionProps}
    >
      {/* A ranked search is one list, best match first: it has no chapters and no sort. */}
      {((onBasisChange && onSortChange && !isRankedSearch) || onViewChange) && (
        <LibraryArrangeBar
          arrangement={arrangement}
          onBasisChange={isRankedSearch ? undefined : onBasisChange}
          onSortChange={isRankedSearch ? undefined : onSortChange}
          view={view}
          onViewChange={onViewChange}
        />
      )}

      {/* Render each non-empty chapter */}
      {chapters.map((chapter, chapterIndex) => (
        <ChapterSection
          showGestureHint={showSwipeHint && chapterIndex === 0}
          key={chapter.key}
          chapterKey={chapter.key}
          label={chapter.label}
          notes={chapter.notes}
          expanded={chapterChoices.get(chapter.key) ?? startsOpen(chapter.key, chapters, notes.length)}
          onExpandedChange={handleExpandedChange}
          isPinned={chapter.key === 'search' ? false : chapter.isPinned}
          onNoteClick={onNoteClick}
          onRetryLockedNote={onRetryLockedNote ?? noop}
          onNoteDelete={onNoteDelete}
          onTogglePin={onTogglePin}
          isCompact={isCompact}
          searchQuery={searchQuery}
          searchMatchTerms={searchMatchTerms}
          isSearching={isSearching}
          animateEntrance={animateEntrance}
          focusedNoteId={focusedNoteId}
          view={view}
          arrangementKey={`${arrangement.basis}:${arrangement.sort}`}
        />
      ))}
    </main>
  );

  return (
    <>
      {/* Wrap with PullToRefresh on touch devices when onRefresh is provided */}
      {isTouchDevice && onRefresh ? (
        <PullToRefresh onRefresh={onRefresh}>
          {libraryContent}
        </PullToRefresh>
      ) : (
        libraryContent
      )}

      {/* Chapter Navigation - Desktop (right sidebar) */}
      <ChapterNav
        chapters={navChapters}
        currentChapter={currentChapter === 'search' ? null : currentChapter}
        onChapterClick={scrollToChapter}
      />

      {/* Time Ribbon - Mobile (bottom scrubber) */}
      <TimeRibbon
        footerRef={footerRef}
        noteCount={notes.length}
        chapters={navChapters}
        currentChapter={currentChapter === 'search' ? null : currentChapter}
        onChapterClick={scrollToChapter}
      />
    </>
  );
}
