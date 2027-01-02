/**
 * When "Swipe right to pin a note." shows: the first three visits on this browser, and not
 * after the reader has pinned a note. A visit is a page load, so coming back from a note
 * does not use one up.
 */
const SWIPE_HINT_STORAGE_KEY = 'yidhan:swipe-hint';
const VISITS = 3;
const DONE = 'done';

let countedThisVisit = false;

export function shouldShowSwipeHint(): boolean {
  try {
    const stored = localStorage.getItem(SWIPE_HINT_STORAGE_KEY);
    if (stored === DONE) return false;
    return countedThisVisit || (Number(stored) || 0) < VISITS;
  } catch {
    // A browser that cannot remember the hint would show it forever.
    return false;
  }
}

export function markSwipeHintShown(): void {
  if (countedThisVisit) return;
  try {
    const stored = localStorage.getItem(SWIPE_HINT_STORAGE_KEY);
    if (stored === DONE) return;
    localStorage.setItem(SWIPE_HINT_STORAGE_KEY, String((Number(stored) || 0) + 1));
    countedThisVisit = true;
  } catch {
    // Nothing to remember it with.
  }
}

export function finishSwipeHint(): void {
  try {
    localStorage.setItem(SWIPE_HINT_STORAGE_KEY, DONE);
  } catch {
    // Nothing to remember it with.
  }
}

export function resetSwipeHintForTests(): void {
  countedThisVisit = false;
}
