/**
 * How the library shows its notes: as cards, or one line per note (roadmap item 30).
 *
 * Display only. The view never changes which chapter a note is in or its order:
 * that is the arrangement's job (`temporalGrouping.ts`).
 */
export type LibraryView = 'cards' | 'list';

export const LIBRARY_VIEW_VALUES: readonly LibraryView[] = ['cards', 'list'];

export const LIBRARY_VIEW_LABELS: Record<LibraryView, string> = {
  cards: 'Cards',
  list: 'List',
};

/** Cards stay the default. */
export const DEFAULT_LIBRARY_VIEW: LibraryView = 'cards';

export function isLibraryView(value: unknown): value is LibraryView {
  return value === 'cards' || value === 'list';
}
