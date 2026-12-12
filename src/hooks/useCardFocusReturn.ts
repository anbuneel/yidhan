/**
 * After leaving a note, put focus back on its card in the library.
 *
 * Fires only on a return from a note the reader opened from the library: not on
 * first load, not after New note, not on a return from a page that opened no note.
 * Focus never moves while a dialog is open or once something else has taken it
 * (the search box, or a card holding J/K focus). `preventScroll` keeps the
 * restored scroll position. The open button's ring is `:focus-visible`, so a
 * mouse or touch return shows no ring.
 */

import { useCallback, useEffect, useRef } from 'react';

/** About half a second: long enough for progressive rendering to reach the card. */
const FOCUS_RETURN_MAX_FRAMES = 30;
/** Frames to watch a focused card in case a re-render replaces it. */
const FOCUS_CONFIRM_FRAMES = 2;
const OPEN_BUTTON_SELECTOR = 'button[aria-label^="Open note:"]';

interface PendingReturn {
  noteId: string;
  /** Card ids in screen order when the note was opened, for the nearest-card fallback. */
  order: string[];
  /** Set once the editor shows the note, so a failed open never fires later. */
  armed: boolean;
}

interface UseCardFocusReturnOptions {
  /** The note open in the editor, or null. */
  openNoteId: string | null;
  /** True while the library is on screen. */
  isLibraryVisible: boolean;
  /** Ids of the notes the library lists now, whether rendered yet or not. */
  libraryNoteIds: readonly string[];
  /** The search box, focused when no card is left. */
  searchInputId: string;
}

function cardIdsOnScreen(): string[] {
  return Array.from(
    document.querySelectorAll<HTMLElement>('[data-library-card-id]'),
    (card) => card.dataset.libraryCardId ?? ''
  );
}

function openButtonOf(noteId: string): HTMLElement | null {
  for (const card of document.querySelectorAll<HTMLElement>('[data-library-card-id]')) {
    if (card.dataset.libraryCardId === noteId) {
      return card.querySelector<HTMLElement>(OPEN_BUTTON_SELECTOR);
    }
  }
  return null;
}

function isDialogOpen(): boolean {
  return document.querySelector('[aria-modal="true"], dialog[open]') !== null;
}

function somethingHasFocus(): boolean {
  const active = document.activeElement;
  return Boolean(active && active !== document.body && active !== document.documentElement);
}

function focusFallback(pending: PendingReturn, searchInputId: string): HTMLElement | null {
  const index = pending.order.indexOf(pending.noteId);
  if (index !== -1) {
    // The card after it first (it moved into the gap), then the one before.
    for (let distance = 1; distance < pending.order.length; distance++) {
      for (const candidate of [pending.order[index + distance], pending.order[index - distance]]) {
        const button = candidate ? openButtonOf(candidate) : null;
        if (button) {
          button.focus({ preventScroll: true });
          return button;
        }
      }
    }
  }
  const firstButton = document.querySelector<HTMLElement>(
    `[data-library-card-id] ${OPEN_BUTTON_SELECTOR}`
  );
  if (firstButton) {
    firstButton.focus({ preventScroll: true });
    return firstButton;
  }
  const search = document.getElementById(searchInputId);
  search?.focus({ preventScroll: true });
  return search;
}

export function useCardFocusReturn({
  openNoteId,
  isLibraryVisible,
  libraryNoteIds,
  searchInputId,
}: UseCardFocusReturnOptions): { noteOpenedFromLibrary: (noteId: string) => void } {
  const pendingRef = useRef<PendingReturn | null>(null);
  const libraryNoteIdsRef = useRef(libraryNoteIds);
  libraryNoteIdsRef.current = libraryNoteIds;

  const noteOpenedFromLibrary = useCallback((noteId: string) => {
    pendingRef.current = { noteId, order: cardIdsOnScreen(), armed: false };
  }, []);

  useEffect(() => {
    const pending = pendingRef.current;
    if (!pending || !openNoteId) return;
    if (openNoteId === pending.noteId) {
      pending.armed = true;
    } else if (pending.armed) {
      // A new note started from the editor: the reader leaves that one.
      pending.noteId = openNoteId;
    } else {
      // Another note opened instead, such as New note from the library.
      pendingRef.current = null;
    }
  }, [openNoteId]);

  useEffect(() => {
    if (!isLibraryVisible) return;
    const pending = pendingRef.current;
    if (!pending) return;
    if (!pending.armed) {
      // The note never opened.
      pendingRef.current = null;
      return;
    }

    // Cleared only once settled, so a Strict Mode re-run can finish the job.
    const settle = () => {
      if (pendingRef.current === pending) pendingRef.current = null;
    };
    let frame: number | null = null;
    let framesLeft = FOCUS_RETURN_MAX_FRAMES;
    let focused: HTMLElement | null = null;
    let checksLeft = FOCUS_CONFIRM_FRAMES;
    const next = () => {
      frame = requestAnimationFrame(attempt);
    };
    const attempt = () => {
      frame = null;
      if (framesLeft-- <= 0) return settle();
      if (focused) {
        // The masonry grid can re-sort its columns just after mounting, which
        // remounts the card. If that dropped focus, put it on the new card.
        if (!focused.isConnected && !somethingHasFocus()) focused = null;
        else if (checksLeft-- > 0) return next();
        else return settle();
      }
      if (somethingHasFocus() || isDialogOpen()) return settle();
      const button = openButtonOf(pending.noteId);
      if (button) {
        button.focus({ preventScroll: true });
        focused = button;
        return next();
      }
      // Listed but not rendered yet: wait a few frames for it.
      if (libraryNoteIdsRef.current.includes(pending.noteId) && framesLeft > FOCUS_CONFIRM_FRAMES) {
        return next();
      }
      focused = focusFallback(pending, searchInputId);
      if (focused) return next();
      settle();
    };
    attempt();
    return () => {
      if (frame !== null) cancelAnimationFrame(frame);
    };
  }, [isLibraryVisible, searchInputId]);

  return { noteOpenedFromLibrary };
}
