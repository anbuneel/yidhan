/**
 * Demo Migration Service
 *
 * Handles migrating demo notes and tags to an authenticated user's account.
 * Separated from demoStorage.ts since it touches offline DB operations.
 */

import type { Note, Tag } from '../types';
import type { DerivedKeys } from '../lib/encryption';
import {
  getDemoDataForMigration,
  clearDemoState,
  deleteDemoNote,
  getDemoState,
  hasDemoState,
  saveDemoState,
} from './demoStorage';
import { createTagOffline, fetchTagsOffline } from './offlineTags';
import { addTagToNoteOffline } from './offlineNotes';
import { createEncryptedNotesBatch } from './encryptedNotes';
import { escapeHtml } from '../utils/sanitize';
import { MAX_NOTE_TITLE_LENGTH } from '../utils/validation';

// ============================================================================
// Types
// ============================================================================

export interface MigrationResult {
  /** Notes that were created (with tags populated) */
  migratedNotes: Note[];
  /** Tags that were newly created (not existing ones) */
  newTags: Tag[];
  /** Notes that could not be saved to the account. They stay in the Practice Space. */
  failedCount: number;
}

/** An account limits a title's length; the Practice Space does not. The body keeps it all. */
function fitTitle(title: string, content: string): { title: string; content: string } {
  const full = title.trim();
  if (full.length <= MAX_NOTE_TITLE_LENGTH) return { title: full, content };
  // Cutting between code units can leave half of an emoji at the end.
  const start = full.slice(0, MAX_NOTE_TITLE_LENGTH - 1).replace(/[\uD800-\uDBFF]$/, '');
  return { title: `${start.trimEnd()}…`, content: `<p>${escapeHtml(full)}</p>${content}` };
}

// ============================================================================
// Migration Function
// ============================================================================

/**
 * Migrate demo notes and tags to authenticated user's account.
 *
 * This function:
 * 1. Fetches existing tags from IndexedDB (avoids race condition with state)
 * 2. Creates new tags or maps demo tags to existing ones
 * 3. Creates each note with its tags, pin and dates (encrypted via E2EE), and removes it
 *    from the Practice Space at once, so a later attempt never copies it again
 * 4. Clears the rest of the demo state once no work is left in it
 *
 * @param userId - The authenticated user's ID
 * @param keys - Encryption keys (required — caller must ensure vault is unlocked)
 * @returns Migration result with notes and tags for UI state updates
 * @throws Error if the tags cannot be read or created. No note has moved by then.
 */
export async function migrateDemoToAccount(
  userId: string,
  keys: DerivedKeys
): Promise<MigrationResult> {
  // Get demo data (includes edited welcome note if applicable)
  const { notes: demoNotes, tags: demoTags } = getDemoDataForMigration();

  if (demoNotes.length === 0) {
    clearDemoState();
    return { migratedNotes: [], newTags: [], failedCount: 0 };
  }

  // Fetch existing tags from IndexedDB to avoid race condition with tags state
  // (tags state might still be empty when migration runs post-hydration)
  const existingTags = await fetchTagsOffline(userId);

  // Each practice tag, by its local ID, as a tag of the account
  const accountTags = new Map<string, Tag>();
  const newTags: Tag[] = [];

  for (const demoTag of demoTags) {
    let tag = existingTags.find((t) => t.name.toLowerCase() === demoTag.name.toLowerCase());
    if (!tag) {
      tag = await createTagOffline(userId, demoTag.name, demoTag.color);
      newTags.push(tag);
    }
    accountTags.set(demoTag.localId, tag);
  }

  const migratedNotes: Note[] = [];
  let failedCount = 0;

  for (const demoNote of demoNotes) {
    // A note that could not be removed afterwards would be copied again on the next load.
    if (!saveDemoState(getDemoState())) {
      failedCount++;
      continue;
    }
    let newNote: Note | undefined;
    try {
      [newNote] = await createEncryptedNotesBatch(userId, [{
        ...fitTitle(demoNote.title, demoNote.content),
        pinned: demoNote.pinned,
        createdAt: new Date(demoNote.createdAt),
        updatedAt: new Date(demoNote.updatedAt),
      }], keys);
      deleteDemoNote(demoNote.localId);
      migratedNotes.push(newNote);

      for (const localTagId of demoNote.tagIds) {
        const tag = accountTags.get(localTagId);
        if (!tag) continue;
        await addTagToNoteOffline(userId, newNote.id, tag.id, { preserveUpdatedAt: true });
        newNote.tags.push(tag);
      }
    } catch (error) {
      console.error('Failed to migrate a demo note:', error);
      if (!newNote) failedCount++;
    }
  }

  if (!hasDemoState()) clearDemoState();

  return { migratedNotes, newTags, failedCount };
}
