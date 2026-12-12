import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  DEFAULT_ARRANGEMENT,
  isChapterBasis,
  isNoteSortKey,
  type ChapterArrangement,
  type ChapterBasis,
  type NoteSortKey,
} from '../utils/temporalGrouping';
import { DEFAULT_LIBRARY_VIEW, isLibraryView, type LibraryView } from '../utils/libraryView';

/** Storage key suffixes (prefixed with userId, as in `useSessionSettings`) */
const STORAGE_KEYS = {
  basis: 'chapter-basis',
  sort: 'note-sort',
  view: 'library-view',
};

/**
 * The Practice Space's storage scope. A signed-out visitor has no user id, so its
 * choices live under `yidhan-demo-…`, beside the Practice Space's notes. Account ids
 * are UUIDs, so this cannot collide with one.
 */
export const PRACTICE_SPACE_SCOPE = 'demo';

const getStorageKey = (userId: string, key: string) => `yidhan-${userId}-${key}`;

function readStored(userId: string | null, key: string): string | null {
  if (!userId) return null;
  try {
    return localStorage.getItem(getStorageKey(userId, key));
  } catch {
    // Storage blocked (private mode, hardened browser): the default arrangement stands.
    return null;
  }
}

function writeStored(userId: string | null, key: string, value: string) {
  if (!userId) return;
  try {
    localStorage.setItem(getStorageKey(userId, key), value);
  } catch {
    // The choice still applies for this session; it just will not be remembered.
  }
}

/**
 * An unrecognised stored value falls back to the default rather than being trusted, so
 * a hand-edited or stale key cannot put the library into a state the code has no
 * ordering for.
 */
function loadArrangement(userId: string | null): ChapterArrangement {
  const basis = readStored(userId, STORAGE_KEYS.basis);
  const sort = readStored(userId, STORAGE_KEYS.sort);

  return {
    basis: isChapterBasis(basis) ? basis : DEFAULT_ARRANGEMENT.basis,
    sort: isNoteSortKey(sort) ? sort : DEFAULT_ARRANGEMENT.sort,
  };
}

function loadView(userId: string | null): LibraryView {
  const view = readStored(userId, STORAGE_KEYS.view);
  return isLibraryView(view) ? view : DEFAULT_LIBRARY_VIEW;
}

export interface UseLibraryArrangementResult {
  /** How the library is currently grouped and ordered */
  arrangement: ChapterArrangement;
  /** Choose the timestamp chapters are grouped by */
  setBasis: (basis: ChapterBasis) => void;
  /** Choose the order of notes within a chapter */
  setSort: (sort: NoteSortKey) => void;
  /** Cards or one line per note. Display only: chapters and order do not change. */
  view: LibraryView;
  setView: (view: LibraryView) => void;
}

/**
 * Hook for the reader's library arrangement: which timestamp decides a chapter, and how
 * notes are ordered inside one.
 *
 * Stored per-user in localStorage, following `useSessionSettings`, so one account's
 * choice does not follow another into the same browser.
 *
 * The view (cards or list) is stored the same way, beside the arrangement.
 *
 * @param userId - Current user's ID, `PRACTICE_SPACE_SCOPE` in the Practice Space, or
 *   null (nothing is remembered)
 */
export function useLibraryArrangement(userId: string | null): UseLibraryArrangementResult {
  const initialArrangement = useMemo(() => loadArrangement(userId), [userId]);
  const [arrangement, setArrangement] = useState<ChapterArrangement>(initialArrangement);
  // Keyed by account and re-read during render, so another account's view never
  // shows for even one frame after a switch.
  const [viewState, setViewState] = useState(() => ({ userId, view: loadView(userId) }));
  if (viewState.userId !== userId) {
    setViewState({ userId, view: loadView(userId) });
  }
  const view = viewState.userId === userId ? viewState.view : loadView(userId);

  // Track previous userId to detect changes
  const prevUserIdRef = useRef(userId);

  // Re-read on account change: syncing state with an external store (localStorage)
  useEffect(() => {
    if (prevUserIdRef.current !== userId) {
      prevUserIdRef.current = userId;
      setArrangement(loadArrangement(userId));
    }
  }, [userId]);

  const setBasis = useCallback((basis: ChapterBasis) => {
    writeStored(userId, STORAGE_KEYS.basis, basis);
    setArrangement((prev) => ({ ...prev, basis }));
  }, [userId]);

  const setSort = useCallback((sort: NoteSortKey) => {
    writeStored(userId, STORAGE_KEYS.sort, sort);
    setArrangement((prev) => ({ ...prev, sort }));
  }, [userId]);

  const setView = useCallback((next: LibraryView) => {
    writeStored(userId, STORAGE_KEYS.view, next);
    setViewState({ userId, view: next });
  }, [userId]);

  return { arrangement, setBasis, setSort, view, setView };
}
