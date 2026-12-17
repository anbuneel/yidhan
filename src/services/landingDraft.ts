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
import { toBase64 } from '../lib/base64';

/** What the sheet shows before anyone types. `index.html`'s shell carries the same text. */
export const SAMPLE_TEXT =
  'Dear Martin,\n\nI’m leaving at the end of March.\n\n[Don’t apologise. Don’t mention the new job.]';

/** SAMPLE_TEXT, encrypted once with a discarded key. The shell carries the same string. */
export const SAMPLE_CIPHERTEXT =
  'V5vNNjYJdYUw7tIwZLNY43Cwbq5klMayS9YPPsENUXD4Nb53USOKhbF3MaHB9stGws6DsvU8pvg/IeRKvmGsVhav4c5J92QrZ/3R+GuvoytQIjCjCaefyUPzg/nnEyPZCY+yVkPZv/LWe+FEJAiBsssmfM9KHyejJ/oLB/Poejtr2kqGdoG4QzsCdZlPRBB0CmXrC3sxlyC0z7lKFw==';

// Module state, so the words survive a visit to /security and the remount when the app
// shell takes over for sign-up.
let text = SAMPLE_TEXT;
let saved: { id: string; text: string; html: string } | null = null;

export const readLandingDraft = () => text;

export function writeLandingDraft(next: string): void {
  text = next;
}

/** Called once someone signs in, so a later sign-out in this tab does not show their words. */
export function forgetLandingDraft(): void {
  text = SAMPLE_TEXT;
  saved = null;
}

/** True once the visitor has written something of their own. */
export const isOwnDraft = (value: string) => value.trim() !== '' && value !== SAMPLE_TEXT;

function toNoteHtml(value: string): string {
  return value
    .split(/\n+/)
    .filter((line) => line.trim())
    .map((line) => `<p>${line.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')}</p>`)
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

let key: Promise<CryptoKey> | null = null;

/**
 * Encrypt the words the way a synced note is (src/lib/encryption.ts): title and content
 * as one JSON blob, AES-256-GCM, a fresh nonce each time. The key is made here, held in
 * memory and never used for anything else.
 */
export async function encryptForDisplay(value: string): Promise<string> {
  key ??= crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, false, ['encrypt']);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const plain = new TextEncoder().encode(JSON.stringify({ title: '', content: toNoteHtml(value) }));
  return toBase64(new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, await key, plain)));
}
