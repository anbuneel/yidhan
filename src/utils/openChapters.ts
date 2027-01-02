import type { LibrarySectionKey } from './temporalGrouping';

/**
 * The chapters the reader opened or closed in this page session. Opening a note unmounts
 * the library, so without this March would be closed again on the way back. Chapter names
 * only, in memory only.
 */
let choices: ReadonlyMap<LibrarySectionKey, boolean> = new Map();

export function getChapterChoices(): ReadonlyMap<LibrarySectionKey, boolean> {
  return choices;
}

export function rememberChapterChoice(key: LibrarySectionKey, open: boolean): ReadonlyMap<LibrarySectionKey, boolean> {
  choices = new Map(choices).set(key, open);
  return choices;
}

export function resetChapterChoicesForTests(): void {
  choices = new Map();
}
