/**
 * The note a visitor types into the landing page's first screen.
 *
 * It stays in memory until the visitor moves on. "Keep writing" and "Create an account"
 * then save it as an ordinary Practice Space note, so it opens at `/demo/n/<id>` and
 * moves into the account at sign-up like any other practice note.
 *
 * On the landing page's critical path: import demoStarters.ts here, not demoStorage.ts.
 */

import { createDefaultState, DEMO_STORAGE_KEY, type DemoState } from './demoStarters';

/** The example the page shows until someone writes. `index.html`'s shell carries the same text. */
export const SAMPLE_TEXT = 'By nine, everyone in the building had received the same letter. Except Sam.';

// Module state, so the words survive a visit to /security and the remount when the app
// shell takes over for sign-up.
let text = '';
let saved: { id: string; text: string; html: string } | null = null;

export const readLandingDraft = () => text;

export function writeLandingDraft(next: string): void {
  text = next;
}

/** Called once someone signs in, so a later sign-out in this tab does not show their words. */
export function forgetLandingDraft(): void {
  text = '';
  saved = null;
}

/** True once the visitor has written something. */
export const isOwnDraft = (value: string) => value.trim() !== '';

/** One paragraph for each line. A blank line inside the text stays, as an empty paragraph. */
function toNoteHtml(value: string): string {
  return value
    .replace(/^\s*\n|\s+$/g, '')
    .split(/\r?\n/)
    .map((line) => `<p>${line.trim() && line.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')}</p>`)
    .join('');
}

/**
 * Save the visitor's words as a Practice Space note and return its id. Returns null when
 * there is nothing of theirs to save, or the browser refuses storage.
 *
 * Saving the same words twice opens the same note. A note edited since in the Practice
 * Space is never overwritten: changed words here become a new note instead.
 */
export function saveLandingDraft(): string | null {
  if (!isOwnDraft(text)) return null;
  const html = toNoteHtml(text);
  try {
    const stored = localStorage.getItem(DEMO_STORAGE_KEY);
    const state: DemoState = stored ? JSON.parse(stored) : createDefaultState();
    const now = Date.now();
    const existing = saved && state.notes.find((note) => note.localId === saved!.id);

    if (existing && saved!.text === text) return existing.localId;
    if (existing && existing.content === saved!.html) {
      existing.content = html;
      existing.updatedAt = now;
      saved = { id: existing.localId, text, html };
    } else {
      const id = crypto.randomUUID();
      state.notes.unshift({
        localId: id, title: '', content: html, pinned: false, tagIds: [], createdAt: now, updatedAt: now,
      });
      state.metadata.totalNotesCreated++;
      saved = { id, text, html };
    }
    localStorage.setItem(DEMO_STORAGE_KEY, JSON.stringify(state));
    return saved.id;
  } catch {
    saved = null;
    return null;
  }
}
