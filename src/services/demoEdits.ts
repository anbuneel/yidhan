/**
 * The changes a visitor makes in the Practice Space. Apart from demoStorage.ts, which the
 * app shell needs for the move into an account: only the Practice Space page loads these.
 */

import { getDemoState, saveDemoState } from './demoStorage';
import { createDefaultState, STARTER_NOTES, type DemoNote, type DemoState, type DemoTag } from './demoStarters';

/** For the changes whose caller tells the visitor through an error. */
function saveOrThrow(state: DemoState): void {
  if (!saveDemoState(state)) throw new Error('Not stored');
}

// ============================================================================
// Note Operations
// ============================================================================

/**
 * Create a new demo note. Returns null when it could not be stored.
 */
export function createDemoNote(
  note: Omit<DemoNote, 'localId' | 'createdAt' | 'updatedAt'>
): DemoNote | null {
  const state = getDemoState();
  const now = Date.now();

  const newNote: DemoNote = {
    ...note,
    localId: crypto.randomUUID(),
    createdAt: now,
    updatedAt: now,
  };

  state.notes.unshift(newNote);
  state.metadata.totalNotesCreated++;
  return saveDemoState(state) ? newNote : null;
}

/**
 * Update an existing demo note. Returns null when there is no such note, and throws when
 * the change could not be stored.
 */
export function updateDemoNote(
  localId: string,
  updates: Partial<Omit<DemoNote, 'localId' | 'createdAt'>>
): DemoNote | null {
  const state = getDemoState();
  const index = state.notes.findIndex((n) => n.localId === localId);

  if (index === -1) return null;

  state.notes[index] = {
    ...state.notes[index],
    ...updates,
    updatedAt: Date.now(),
  };

  saveOrThrow(state);
  return state.notes[index];
}

/** Restore a Practice Space note after a short-lived Undo action. */
export function restoreDemoNote(note: DemoNote): boolean {
  const state = getDemoState();
  if (state.notes.some((existing) => existing.localId === note.localId)) return false;

  state.notes.unshift(note);
  return saveDemoState(state);
}

/**
 * Get a single demo note by localId
 */
export function getDemoNote(localId: string): DemoNote | null {
  const state = getDemoState();
  return state.notes.find((n) => n.localId === localId) ?? null;
}

/**
 * Ensure a specific current starter note exists in demo storage and return it.
 * - If a note with this localId already exists (untouched or edited), return it untouched.
 * - If it is a current starter missing from storage (deleted or pre-2026-11-10 storage),
 *   add just that one starter (and any default tags it references) without disturbing
 *   existing notes.
 * - If the id is not a current starter, or it cannot be stored, return null.
 */
export function ensureDemoStarterNote(starterId: string): DemoNote | null {
  const state = getDemoState();
  const existing = state.notes.find((n) => n.localId === starterId);
  if (existing) return existing;

  const starter = STARTER_NOTES.find((s) => s.localId === starterId);
  if (!starter) return null;

  const now = Date.now();
  const added: DemoNote = {
    ...starter,
    tagIds: [...starter.tagIds],
    createdAt: now,
    updatedAt: now,
  };
  state.notes.unshift(added);

  if (added.tagIds.length > 0) {
    const knownTagIds = new Set(state.tags.map((t) => t.localId));
    const defaultTags = createDefaultState().tags;
    for (const tagId of added.tagIds) {
      if (knownTagIds.has(tagId)) continue;
      const defaultTag = defaultTags.find((t) => t.localId === tagId);
      if (defaultTag) {
        state.tags.push(defaultTag);
        knownTagIds.add(tagId);
      }
    }
  }

  return saveDemoState(state) ? added : null;
}

// ============================================================================
// Tag Operations
// ============================================================================

/**
 * Create a new demo tag
 */
export function createDemoTag(tag: Omit<DemoTag, 'localId' | 'createdAt'>): DemoTag {
  const state = getDemoState();

  const newTag: DemoTag = {
    ...tag,
    localId: crypto.randomUUID(),
    createdAt: Date.now(),
  };

  state.tags.push(newTag);
  saveOrThrow(state);

  return newTag;
}

/**
 * Update an existing demo tag
 */
export function updateDemoTag(
  localId: string,
  updates: Partial<Omit<DemoTag, 'localId' | 'createdAt'>>
): DemoTag | null {
  const state = getDemoState();
  const index = state.tags.findIndex((t) => t.localId === localId);

  if (index === -1) return null;

  state.tags[index] = {
    ...state.tags[index],
    ...updates,
  };

  saveOrThrow(state);
  return state.tags[index];
}

/**
 * Delete a demo tag (also removes from all notes)
 */
export function deleteDemoTag(localId: string): boolean {
  const state = getDemoState();
  const index = state.tags.findIndex((t) => t.localId === localId);

  if (index === -1) return false;

  // Remove tag from all notes
  state.notes.forEach((note) => {
    note.tagIds = note.tagIds.filter((id) => id !== localId);
  });

  state.tags.splice(index, 1);
  return saveDemoState(state);
}

// ============================================================================
// Note-Tag Operations
// ============================================================================

/**
 * Add a tag to a note
 */
export function addTagToDemoNote(noteLocalId: string, tagLocalId: string): boolean {
  const state = getDemoState();
  const note = state.notes.find((n) => n.localId === noteLocalId);
  const tag = state.tags.find((t) => t.localId === tagLocalId);

  if (!note || !tag) return false;
  if (note.tagIds.includes(tagLocalId)) return true; // Already has tag

  note.tagIds.push(tagLocalId);
  note.updatedAt = Date.now();
  return saveDemoState(state);
}

/**
 * Remove a tag from a note
 */
export function removeTagFromDemoNote(noteLocalId: string, tagLocalId: string): boolean {
  const state = getDemoState();
  const note = state.notes.find((n) => n.localId === noteLocalId);

  if (!note) return false;

  const index = note.tagIds.indexOf(tagLocalId);
  if (index === -1) return false;

  note.tagIds.splice(index, 1);
  note.updatedAt = Date.now();
  return saveDemoState(state);
}

// ============================================================================
// Metadata Operations
// ============================================================================

/**
 * Dismiss the soft signup prompt
 */
export function dismissDemoPrompt(): void {
  const state = getDemoState();
  state.metadata.promptDismissedAt = Date.now();
  saveDemoState(state);
}

/**
 * Dismiss the impermanence ribbon
 */
export function dismissDemoRibbon(): void {
  const state = getDemoState();
  state.metadata.ribbonDismissedAt = Date.now();
  saveDemoState(state);
}
