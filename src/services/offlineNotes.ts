/**
 * Offline Notes Service
 *
 * Provides offline-first note operations using IndexedDB (Dexie.js).
 * All writes go to IndexedDB first (optimistic), then queue for sync.
 * The sync engine (Phase 3) will process the queue when online.
 */

import { supabase, fetchAllPaginated } from '../lib/supabase';
import {
  getOfflineDb,
  clearOfflineDb,
  hasOfflineDb,
  createPendingSyncQueueEntry,
  type LocalNote,
  type LocalTag,
  type LocalNoteTag,
  type HydrationMetaRecord,
  type SyncQueueEntry,
  type SyncOperation,
  HYDRATION_META_KEY,
  OFFLINE_CACHE_SCHEMA_VERSION,
} from '../lib/offlineDb';
import { fetchNoteTagRows } from './noteTagSync';
import type { Note, Tag, TagColor } from '../types';
import type { DbNote, DbTag } from '../types/database';
import {
  addReliabilityBreadcrumb as addHydrationBreadcrumb,
  reportReliabilityIssue,
} from '../utils/reliabilityTelemetry';
import {
  assertLaunchEncryptedAppNote,
  assertLaunchEncryptedDbNote,
} from '../utils/noteEncryptionInvariant';

// Convert LocalNote to App Note
function localNoteToNote(localNote: LocalNote, tags: Tag[] = []): Note {
  return {
    id: localNote.id,
    title: localNote.title,
    content: localNote.content,
    createdAt: new Date(localNote.createdAt),
    updatedAt: new Date(localNote.updatedAt),
    tags,
    pinned: localNote.pinned,
    deletedAt: localNote.deletedAt ? new Date(localNote.deletedAt) : null,
    syncStatus: localNote.syncStatus,
    encryptedPayload: localNote.encryptedPayload,
    encryptionIv: localNote.encryptionIv,
    encryptionVersion: localNote.encryptionVersion,
    contentHash: localNote.contentHash,
    confirmedContentHash: localNote.confirmedContentHash,
  };
}

// Convert LocalTag to App Tag
function localTagToTag(localTag: LocalTag): Tag {
  return {
    id: localTag.id,
    name: localTag.name,
    color: localTag.color as TagColor,
    createdAt: new Date(localTag.createdAt),
    updatedAt: localTag.serverUpdatedAt ? new Date(localTag.serverUpdatedAt) : undefined,
  };
}

// Convert DB Note to LocalNote
function dbNoteToLocal(dbNote: DbNote, userId: string): LocalNote {
  assertLaunchEncryptedDbNote(dbNote, dbNote.id, 'to cache');

  // Use server timestamp for lastSyncedAt to avoid clock skew issues
  const serverTime = new Date(dbNote.updated_at).getTime();
  const displayTime = new Date(dbNote.display_updated_at ?? dbNote.updated_at).getTime();
  return {
    id: dbNote.id,
    userId,
    title: '',
    content: '',
    pinned: dbNote.pinned ?? false,
    deletedAt: dbNote.deleted_at ? new Date(dbNote.deleted_at).getTime() : null,
    createdAt: new Date(dbNote.created_at).getTime(),
    updatedAt: displayTime,
    syncStatus: 'synced',
    lastSyncedAt: serverTime,
    serverUpdatedAt: serverTime,
    localUpdatedAt: serverTime,
    encryptedPayload: dbNote.encrypted_payload ?? null,
    encryptionIv: dbNote.encryption_iv ?? null,
    encryptionVersion: dbNote.encryption_version ?? null,
    contentHash: dbNote.content_hash ?? null,
    confirmedContentHash: dbNote.content_hash ?? null,
  };
}

// Convert DB Tag to LocalTag
function dbTagToLocal(dbTag: DbTag, userId: string): LocalTag {
  const serverTime = new Date(dbTag.updated_at).getTime();
  return {
    id: dbTag.id,
    userId,
    name: dbTag.name,
    color: dbTag.color,
    createdAt: new Date(dbTag.created_at).getTime(),
    syncStatus: 'synced',
    lastSyncedAt: serverTime,
    serverUpdatedAt: serverTime,
    localUpdatedAt: serverTime,
  };
}

/** Whether a queue entry adds or removes a tag link of this note or this tag. */
export function isTagLinkOf(entry: SyncQueueEntry, of: { noteId: string } | { tagId: string }): boolean {
  if (entry.entityType !== 'noteTag') return false;
  return 'noteId' in of
    ? entry.entityId.startsWith(`${of.noteId}:`)
    : entry.entityId.endsWith(`:${of.tagId}`);
}

function getQueueEntryStatus(entry: SyncQueueEntry): 'pending' | 'blocked' {
  return entry.status ?? 'pending';
}


function buildHydrationMeta(
  current: HydrationMetaRecord | undefined,
  status: HydrationMetaRecord['status'],
  lastHydratedAt: number | null = current?.lastHydratedAt ?? null
): HydrationMetaRecord {
  return {
    key: HYDRATION_META_KEY,
    status,
    lastHydratedAt,
    cacheSchemaVersion: OFFLINE_CACHE_SCHEMA_VERSION,
    updatedAt: Date.now(),
  };
}

async function getHydrationMeta(
  userId: string
): Promise<HydrationMetaRecord | undefined> {
  const db = getOfflineDb(userId);
  return db.meta.get(HYDRATION_META_KEY);
}

async function setHydrationMeta(
  userId: string,
  status: HydrationMetaRecord['status'],
  lastHydratedAt?: number | null
): Promise<void> {
  const db = getOfflineDb(userId);
  const current = await db.meta.get(HYDRATION_META_KEY);
  await db.meta.put(buildHydrationMeta(current, status, lastHydratedAt));
}

async function hasQueuedSyncWork(userId: string): Promise<boolean> {
  const { pendingCount, blockedCount } = await getSyncQueueCounts(userId);
  return pendingCount > 0 || blockedCount > 0;
}

/**
 * Remove the queued changes a new one replaces. Blocked ones go too: Retry would send them
 * after the newer change and undo it. A `create` is never removed, blocked or not, because
 * it can be the only copy of the note.
 */
async function compactQueueForEntity(
  userId: string,
  operation: SyncOperation,
  entityType: 'note' | 'tag' | 'noteTag',
  entityId: string
): Promise<void> {
  const db = getOfflineDb(userId);
  const entries = await db.syncQueue
    .where('entityId')
    .equals(entityId)
    .and((entry) => entry.entityType === entityType)
    .toArray();

  const idsToDelete = entries
    .filter((entry) => {
      if (operation === 'update') {
        return entry.operation === 'update';
      }

      if (operation === 'pin') {
        return entry.operation === 'pin';
      }

      if (operation === 'delete') {
        return entry.operation !== 'create';
      }

      if (operation === 'soft_delete' || operation === 'restore') {
        return entry.operation === 'soft_delete' || entry.operation === 'restore';
      }

      if (entityType === 'noteTag') {
        return entry.operation === 'add_tag' || entry.operation === 'remove_tag';
      }

      return false;
    })
    .map((entry) => entry.id)
    .filter((id): id is number => typeof id === 'number');

  if (idsToDelete.length > 0) {
    await db.syncQueue.bulkDelete(idsToDelete);
  }
}

/**
 * Hydrate IndexedDB from Supabase
 * Called on login to populate local database with server data
 */
export async function hydrateFromServer(userId: string): Promise<void> {
  const db = getOfflineDb(userId);

  if (await hasQueuedSyncWork(userId)) {
    addHydrationBreadcrumb({
      category: 'hydration',
      message: 'Skipped hydration because queued local changes exist',
      level: 'warning',
      data: {
        reason: 'queued_local_changes',
      },
    });
    console.warn('Skipping startup hydration because local queued changes exist');
    return;
  }

  await setHydrationMeta(userId, 'in_progress');
  addHydrationBreadcrumb({
    category: 'hydration',
    message: 'Hydration started',
  });

  try {
    // Every read is paged: the server caps a reply at 1,000 rows, and a short listing
    // here both leaves notes off this device and prunes the synced copies it lacks.
    // A failed page therefore throws before anything is written.
    const { data: notesData, error: notesError } = await fetchAllPaginated(() =>
      supabase.from('notes').select('*')
    );

    if (notesError) {
      console.error('Error fetching notes for hydration:', notesError);
      throw notesError;
    }

    const { data: tagsData, error: tagsError } = await fetchAllPaginated(() =>
      supabase.from('tags').select('*')
    );

    if (tagsError) {
      console.error('Error fetching tags for hydration:', tagsError);
      throw tagsError;
    }

    const noteTagsData = await fetchNoteTagRows();

    const hydratedAt = Date.now();

    // Merge server state into IndexedDB without wiping local state wholesale
    await db.transaction('rw', [db.notes, db.tags, db.noteTags, db.meta], async () => {
      const localNotes = await db.notes.toArray();
      const localTags = await db.tags.toArray();
      const localNoteTags = await db.noteTags.toArray();
      const localNotesById = new Map(localNotes.map((note) => [note.id, note]));
      const mergedNotes = notesData.map((n) => {
        const serverNote = dbNoteToLocal(n as DbNote, userId);
        const localNote = localNotesById.get(serverNote.id);

        // Preserve unresolved local state so hydration cannot erase
        // conflict or otherwise non-synced edits after metadata resets.
        if (localNote && localNote.syncStatus !== 'synced') {
          return localNote;
        }

        return serverNote;
      });
      const mergedTags = tagsData.map((t) => dbTagToLocal(t as DbTag, userId));
      const mergedNoteTags: LocalNoteTag[] = noteTagsData.map((nt) => ({
        noteId: nt.note_id,
        tagId: nt.tag_id,
        syncStatus: 'synced' as const,
        lastSyncedAt: hydratedAt,
      }));

      const serverNoteIds = new Set(notesData.map((note) => note.id));
      const serverTagIds = new Set(mergedTags.map((tag) => tag.id));
      const serverNoteTagKeys = new Set(
        mergedNoteTags.map((noteTag) => `${noteTag.noteId}:${noteTag.tagId}`)
      );

      const syncedNoteIdsToDelete = localNotes
        .filter((note) => note.syncStatus === 'synced' && !serverNoteIds.has(note.id))
        .map((note) => note.id);
      if (syncedNoteIdsToDelete.length > 0) {
        await db.notes.bulkDelete(syncedNoteIdsToDelete);
      }

      const syncedTagIdsToDelete = localTags
        .filter((tag) => tag.syncStatus === 'synced' && !serverTagIds.has(tag.id))
        .map((tag) => tag.id);
      if (syncedTagIdsToDelete.length > 0) {
        await db.tags.bulkDelete(syncedTagIdsToDelete);
      }

      const syncedNoteTagsToDelete = localNoteTags
        .filter(
          (noteTag) =>
            noteTag.syncStatus === 'synced' &&
            !serverNoteTagKeys.has(`${noteTag.noteId}:${noteTag.tagId}`)
        )
        .map((noteTag) => [noteTag.noteId, noteTag.tagId] as [string, string]);
      for (const key of syncedNoteTagsToDelete) {
        await db.noteTags.delete(key);
      }

      if (mergedNotes.length > 0) {
        await db.notes.bulkPut(mergedNotes);
      }

      if (mergedTags.length > 0) {
        await db.tags.bulkPut(mergedTags);
      }

      if (mergedNoteTags.length > 0) {
        await db.noteTags.bulkPut(mergedNoteTags);
      }

      await db.meta.put({
        key: HYDRATION_META_KEY,
        status: 'complete',
        lastHydratedAt: hydratedAt,
        cacheSchemaVersion: OFFLINE_CACHE_SCHEMA_VERSION,
        updatedAt: hydratedAt,
      });
    });

    addHydrationBreadcrumb({
      category: 'hydration',
      message: 'Hydration completed',
      data: {
        noteCount: notesData.length,
        tagCount: tagsData.length,
        noteTagCount: noteTagsData.length,
      },
    });
    console.log(`Hydrated offline DB: ${notesData.length} notes, ${tagsData.length} tags`);
  } catch (error) {
    try {
      await setHydrationMeta(userId, 'never');
    } catch (metaError) {
      console.warn('Failed to reset hydration metadata after error:', metaError);
    }
    addHydrationBreadcrumb({
      category: 'hydration',
      message: 'Hydration failed',
      level: 'warning',
      data: {
        error: error instanceof Error ? error.message : String(error),
      },
    });
    throw error;
  }
}

/**
 * Check if offline database needs hydration
 * Includes timeout protection for Android WebView where IndexedDB operations can hang
 */
export async function needsHydration(userId: string): Promise<boolean> {
  const TIMEOUT_MS = 5000; // 5 second timeout for entire operation

  try {
    // Wrap the entire operation in a timeout
    const checkHydration = async (): Promise<boolean> => {
      const exists = await hasOfflineDb(userId);
      if (!exists) return true;
      if (await hasQueuedSyncWork(userId)) return false;

      const meta = await getHydrationMeta(userId);
      if (!meta) return true;
      if (meta.cacheSchemaVersion !== OFFLINE_CACHE_SCHEMA_VERSION) return true;
      return meta.status !== 'complete';
    };

    // Use Promise.race with a timeout that properly resolves/rejects
    const result = await Promise.race([
      checkHydration(),
      new Promise<boolean>((_, reject) =>
        setTimeout(() => reject(new Error('needsHydration timeout')), TIMEOUT_MS)
      ),
    ]);

    return result;
  } catch (error) {
    // If check fails or times out, assume we need hydration (safe default)
    // This triggers a fresh hydration from server which is the safest path
    console.warn('needsHydration check failed, assuming hydration needed:', error);
    return true;
  }
}

/**
 * Fetch all active notes from IndexedDB
 * Falls back to server if offline DB is empty
 */
export async function fetchNotesOffline(
  userId: string,
  filterTagIds?: string[]
): Promise<Note[]> {
  const db = getOfflineDb(userId);

  // Get all notes and filter in JS - Dexie null indexing is unreliable
  const notes = (await db.notes.toArray())
    .filter((n) => n.deletedAt === null)
    .sort((a, b) => {
      if (a.pinned !== b.pinned) return b.pinned ? 1 : -1;
      return b.updatedAt - a.updatedAt;
    });

  // Get all tags for these notes
  const noteIds = notes.map((n) => n.id);
  const noteTags = await db.noteTags.where('noteId').anyOf(noteIds).toArray();
  const tagIds = [...new Set(noteTags.map((nt) => nt.tagId))];
  const tags = tagIds.length > 0 ? await db.tags.where('id').anyOf(tagIds).toArray() : [];
  const tagMap = new Map(tags.map((t) => [t.id, localTagToTag(t)]));

  // Build note-to-tags mapping
  const noteTagMap = new Map<string, Tag[]>();
  for (const nt of noteTags) {
    const tag = tagMap.get(nt.tagId);
    if (tag) {
      const existing = noteTagMap.get(nt.noteId) || [];
      existing.push(tag);
      noteTagMap.set(nt.noteId, existing);
    }
  }

  // Convert to app notes
  let result = notes.map((n) => localNoteToNote(n, noteTagMap.get(n.id) || []));

  // Apply tag filter if provided (AND logic)
  if (filterTagIds && filterTagIds.length > 0) {
    result = result.filter((note) => {
      const noteTagIds = note.tags.map((t) => t.id);
      return filterTagIds.every((tagId) => noteTagIds.includes(tagId));
    });
  }

  return result;
}

/**
 * Fetch all tags from IndexedDB
 */
export async function fetchTagsOffline(userId: string): Promise<Tag[]> {
  const db = getOfflineDb(userId);
  const tags = await db.tags.toArray();
  return tags.map(localTagToTag);
}

/**
 * Fetch faded (soft-deleted) notes from IndexedDB
 */
export async function fetchFadedNotesOffline(userId: string): Promise<Note[]> {
  const db = getOfflineDb(userId);

  // Get all soft-deleted notes, sorted by deletedAt descending (most recently deleted first)
  const notes = (await db.notes
    .filter((n) => n.deletedAt !== null)
    .toArray())
    .sort((a, b) => (b.deletedAt || 0) - (a.deletedAt || 0));

  // Get tags for these notes (same as above)
  const noteIds = notes.map((n) => n.id);
  const noteTags = noteIds.length > 0
    ? await db.noteTags.where('noteId').anyOf(noteIds).toArray()
    : [];
  const tagIds = [...new Set(noteTags.map((nt) => nt.tagId))];
  const tags = tagIds.length > 0 ? await db.tags.where('id').anyOf(tagIds).toArray() : [];
  const tagMap = new Map(tags.map((t) => [t.id, localTagToTag(t)]));

  const noteTagMap = new Map<string, Tag[]>();
  for (const nt of noteTags) {
    const tag = tagMap.get(nt.tagId);
    if (tag) {
      const existing = noteTagMap.get(nt.noteId) || [];
      existing.push(tag);
      noteTagMap.set(nt.noteId, existing);
    }
  }

  return notes.map((n) => localNoteToNote(n, noteTagMap.get(n.id) || []));
}

/**
 * Count faded notes in IndexedDB
 */
export async function countFadedNotesOffline(userId: string): Promise<number> {
  const db = getOfflineDb(userId);
  return db.notes.filter((n) => n.deletedAt !== null).count();
}

/**
 * Clear offline database on logout
 */
export async function clearOfflineData(): Promise<void> {
  await clearOfflineDb();
}

// ============================================
// WRITE OPERATIONS (Phase 2)
// All writes go to IndexedDB first, then queue for sync
// ============================================

/**
 * Add an operation to the sync queue
 */
export async function queueSyncOperation(
  userId: string,
  operation: SyncOperation,
  entityType: 'note' | 'tag' | 'noteTag',
  entityId: string,
  payload: unknown
): Promise<string> {
  const db = getOfflineDb(userId);
  await compactQueueForEntity(userId, operation, entityType, entityId);

  const entry = createPendingSyncQueueEntry({
    operation,
    entityType,
    entityId,
    payload,
  });

  await db.syncQueue.add(entry);
  return entry.clientMutationId;
}

/**
 * Soft-delete a note offline (move to Faded Notes)
 */
export async function softDeleteNoteOffline(
  userId: string,
  noteId: string
): Promise<void> {
  const db = getOfflineDb(userId);
  const now = Date.now();

  const existing = await db.notes.get(noteId);
  if (!existing) {
    throw new Error(`Note ${noteId} not found in offline database`);
  }

  // Update with soft-delete timestamp
  await db.notes.update(noteId, {
    deletedAt: now,
    updatedAt: now,
    localUpdatedAt: now,
    syncStatus: 'pending',
  });

  // Queue for sync
  await queueSyncOperation(userId, 'soft_delete', 'note', noteId, {
    deletedAt: new Date(now).toISOString(),
  });
}

/**
 * Restore a soft-deleted note offline
 */
export async function restoreNoteOffline(
  userId: string,
  noteId: string
): Promise<void> {
  const db = getOfflineDb(userId);
  const now = Date.now();

  const existing = await db.notes.get(noteId);
  if (!existing) {
    throw new Error(`Note ${noteId} not found in offline database`);
  }

  // Clear soft-delete timestamp
  await db.notes.update(noteId, {
    deletedAt: null,
    updatedAt: now,
    localUpdatedAt: now,
    syncStatus: 'pending',
  });

  // Queue for sync
  await queueSyncOperation(userId, 'restore', 'note', noteId, {});
}

/**
 * Permanently delete a note offline
 */
export async function permanentDeleteNoteOffline(
  userId: string,
  noteId: string
): Promise<void> {
  const db = getOfflineDb(userId);

  // Delete from IndexedDB
  await db.transaction('rw', [db.notes, db.noteTags, db.syncQueue], async () => {
    // Remove note
    await db.notes.delete(noteId);

    // Remove related note-tag relationships
    await db.noteTags.where('noteId').equals(noteId).delete();

    // Remove any queued sync operations for this note, and for its tag links, which are
    // queued as `noteId:tagId`. The server refuses a link to a note that is gone.
    await db.syncQueue
      .filter((entry) => entry.entityId === noteId || isTagLinkOf(entry, { noteId }))
      .delete();
  });

  // Queue for sync (server delete)
  await queueSyncOperation(userId, 'delete', 'note', noteId, {});
}

/**
 * Remove faded records locally after the server has already released them all.
 *
 * This deliberately does not queue delete operations: `emptyFadedNotes()` has
 * completed the authoritative server mutation. Leaving the records behind would
 * make a data-derived badge stale until realtime happened to arrive.
 */
export async function removeFadedNotesAfterServerEmpty(userId: string): Promise<void> {
  const db = getOfflineDb(userId);
  const fadedIds = (await db.notes.filter((note) => note.deletedAt !== null).toArray())
    .map((note) => note.id);

  if (fadedIds.length === 0) return;

  await db.transaction('rw', [db.notes, db.noteTags, db.syncQueue], async () => {
    for (const noteId of fadedIds) {
      await db.notes.delete(noteId);
      await db.noteTags.where('noteId').equals(noteId).delete();
      await db.syncQueue
        .filter((entry) => entry.entityId === noteId || isTagLinkOf(entry, { noteId }))
        .delete();
    }
  });
}

/**
 * Toggle pin status offline
 */
export async function toggleNotePinOffline(
  userId: string,
  noteId: string,
  pinned: boolean
): Promise<void> {
  const db = getOfflineDb(userId);
  const now = Date.now();

  const existing = await db.notes.get(noteId);
  if (!existing) {
    throw new Error(`Note ${noteId} not found in offline database`);
  }

  // Update pin status
  await db.notes.update(noteId, {
    pinned,
    updatedAt: now,
    localUpdatedAt: now,
    syncStatus: 'pending',
  });

  // Queue for sync
  await queueSyncOperation(userId, 'pin', 'note', noteId, { pinned });
}

/**
 * Add a tag to a note offline
 */
export async function addTagToNoteOffline(
  userId: string,
  noteId: string,
  tagId: string,
  options?: { preserveUpdatedAt?: boolean }
): Promise<void> {
  const db = getOfflineDb(userId);
  const now = Date.now();

  // Check if relationship already exists
  const existing = await db.noteTags
    .where('[noteId+tagId]')
    .equals([noteId, tagId])
    .first();

  if (existing) {
    return; // Already exists
  }

  // Add note-tag relationship
  const noteTag: LocalNoteTag = {
    noteId,
    tagId,
    syncStatus: 'pending',
    lastSyncedAt: null,
  };

  await db.noteTags.add(noteTag);

  if (!options?.preserveUpdatedAt) {
    // Tag changes count as note activity unless we're reconstructing an import.
    await db.notes.update(noteId, {
      updatedAt: now,
      localUpdatedAt: now,
    });
  }

  // Queue for sync
  await queueSyncOperation(userId, 'add_tag', 'noteTag', `${noteId}:${tagId}`, {
    noteId,
    tagId,
  });
}

/**
 * Remove a tag from a note offline
 */
export async function removeTagFromNoteOffline(
  userId: string,
  noteId: string,
  tagId: string
): Promise<void> {
  const db = getOfflineDb(userId);
  const now = Date.now();

  // Remove note-tag relationship
  await db.noteTags.where('[noteId+tagId]').equals([noteId, tagId]).delete();

  // Update note's updatedAt
  await db.notes.update(noteId, {
    updatedAt: now,
    localUpdatedAt: now,
  });

  // Queue for sync
  await queueSyncOperation(userId, 'remove_tag', 'noteTag', `${noteId}:${tagId}`, {
    noteId,
    tagId,
  });
}

/**
 * Get pending sync queue entries
 * Returns entries in FIFO order, respecting dependencies
 */
export async function getPendingSyncQueue(userId: string): Promise<SyncQueueEntry[]> {
  const db = getOfflineDb(userId);

  const entries = (await db.syncQueue.orderBy('createdAt').toArray())
    .filter((entry) => getQueueEntryStatus(entry) === 'pending');

  // Dependency ordering: creates before add_tag, notes/tags before noteTags
  // Sort by: 1) create operations first, 2) note/tag entities before noteTag
  return entries.sort((a, b) => {
    // Creates always first
    if (a.operation === 'create' && b.operation !== 'create') return -1;
    if (b.operation === 'create' && a.operation !== 'create') return 1;

    // Notes and tags before noteTags
    if (a.entityType !== 'noteTag' && b.entityType === 'noteTag') return -1;
    if (b.entityType !== 'noteTag' && a.entityType === 'noteTag') return 1;

    // Otherwise maintain FIFO order
    return a.createdAt - b.createdAt;
  });
}

/**
 * Remove a processed sync queue entry
 */
export async function removeSyncQueueEntry(
  userId: string,
  clientMutationId: string,
  entryId?: number
): Promise<void> {
  const db = getOfflineDb(userId);
  if (typeof entryId === 'number') {
    await db.syncQueue.delete(entryId);
  } else {
    await db.syncQueue.where('clientMutationId').equals(clientMutationId).delete();
  }
}

export async function updateSyncQueueEntry(
  userId: string,
  entry: SyncQueueEntry,
  updates: Partial<SyncQueueEntry>
): Promise<void> {
  const db = getOfflineDb(userId);
  const payload = {
    ...updates,
    updatedAt: updates.updatedAt ?? Date.now(),
  };

  if (typeof entry.id === 'number') {
    await db.syncQueue.update(entry.id, payload);
  } else {
    await db.syncQueue
      .where('clientMutationId')
      .equals(entry.clientMutationId)
      .modify(payload);
  }
}

export async function markSyncQueueEntryBlocked(
  userId: string,
  entry: SyncQueueEntry,
  retryCount: number,
  lastError: string
): Promise<void> {
  const now = Date.now();
  await updateSyncQueueEntry(userId, entry, {
    status: 'blocked',
    retryCount,
    lastError,
    lastAttemptAt: now,
    blockedAt: now,
  });
}

/**
 * Whether this device has since moved away from what a blocked entry would send: a fade
 * for a note that is not faded here, a pin the note no longer has, a link since removed.
 * `compactQueueForEntity` removes these as the newer change is queued. This catches the
 * ones left by app versions that did not, and by a server change applied here since.
 */
async function isUndoneLocally(userId: string, entry: SyncQueueEntry): Promise<boolean> {
  const db = getOfflineDb(userId);

  if (entry.operation === 'add_tag' || entry.operation === 'remove_tag') {
    const { noteId, tagId } = entry.payload as { noteId: string; tagId: string };
    const linked = (await db.noteTags.get([noteId, tagId])) !== undefined;
    return linked !== (entry.operation === 'add_tag');
  }

  if (entry.entityType !== 'note') return false;
  const note = await db.notes.get(entry.entityId);
  if (!note) return false;
  if (entry.operation === 'soft_delete') return note.deletedAt === null;
  if (entry.operation === 'restore') return note.deletedAt !== null;
  if (entry.operation === 'pin') {
    return note.pinned !== (entry.payload as { pinned: boolean }).pinned;
  }
  return false;
}

/**
 * Put blocked entries back in the queue, except those the device has since undone, which
 * are removed. Returns how many blocked entries were cleared either way.
 */
export async function retryBlockedSyncEntries(userId: string): Promise<number> {
  const db = getOfflineDb(userId);
  const blockedEntries = await db.syncQueue
    .filter((entry) => getQueueEntryStatus(entry) === 'blocked')
    .toArray();

  if (blockedEntries.length === 0) {
    return 0;
  }

  const now = Date.now();
  await db.transaction('rw', [db.syncQueue, db.notes, db.noteTags], async () => {
    for (const entry of blockedEntries) {
      if (await isUndoneLocally(userId, entry)) {
        await removeSyncQueueEntry(userId, entry.clientMutationId, entry.id);
        continue;
      }
      await updateSyncQueueEntry(userId, entry, {
        status: 'pending',
        retryCount: 0,
        lastError: null,
        lastAttemptAt: null,
        blockedAt: null,
        updatedAt: now,
      });
    }
  });

  return blockedEntries.length;
}

/**
 * Mark a note as synced after successful server sync
 *
 * IMPORTANT: Uses server timestamp for lastSyncedAt to avoid clock skew issues.
 * Previously used Date.now() which caused false conflicts when client clock
 * was behind server clock (common with NTP differences between devices).
 */
export async function markNoteSynced(
  userId: string,
  noteId: string,
  serverUpdatedAt: Date,
  confirmedHash?: string | null
): Promise<void> {
  const db = getOfflineDb(userId);
  // Use server timestamp to keep all sync comparisons in same clock domain
  const serverTime = serverUpdatedAt.getTime();

  await db.transaction('rw', db.notes, async () => {
    const note = await db.notes.get(noteId);
    if (!note) return;
    const confirmedContentHash = confirmedHash === undefined ? note.confirmedContentHash : confirmedHash;
    await db.notes.update(noteId, {
      syncStatus: !note.contentHash || confirmedContentHash === note.contentHash ? 'synced' : 'pending',
      confirmedContentHash,
      lastSyncedAt: serverTime,
      serverUpdatedAt: serverTime,
    });
  });
}

/**
 * Get count of pending sync operations
 */
export async function getSyncQueueCounts(
  userId: string
): Promise<{ pendingCount: number; blockedCount: number }> {
  const db = getOfflineDb(userId);
  const [pendingCount, blockedCount] = await Promise.all([
    db.syncQueue.where('status').equals('pending').count(),
    db.syncQueue.where('status').equals('blocked').count(),
  ]);

  return { pendingCount, blockedCount };
}

/**
 * Counts and blocked reason from a single pass over the queue.
 *
 * Reading the count and the reason as separate queries lets them disagree when
 * a sync run lands between the two, which surfaces as "N blocked" with no
 * reason attached — the exact confusing state the reason exists to remove.
 */
/**
 * Drop queued `create` entries for a note that demonstrably exists on the server.
 *
 * A `create` is never compacted away (compactQueueForEntity keeps it, and an
 * `update` only compacts other updates). So once a
 * later operation rebuilds the row, the dead create lingers and the indicator
 * reports a block for a note that is fully synced — until someone clicks retry
 * and the create's own idempotency check quietly resolves it. Clearing it here
 * reaches the same conclusion without making the user chase a phantom.
 */
export async function clearQueuedNoteCreates(userId: string, noteId: string): Promise<number> {
  const db = getOfflineDb(userId);

  return db.syncQueue
    .where('entityId')
    .equals(noteId)
    .and((entry) => entry.entityType === 'note' && entry.operation === 'create')
    .delete();
}

export async function getSyncQueueSnapshot(userId: string): Promise<{
  pendingCount: number;
  blockedCount: number;
  blockedReason: string | null;
}> {
  const db = getOfflineDb(userId);

  return db.transaction('r', db.syncQueue, async () => {
    const entries = await db.syncQueue.toArray();
    const blocked = entries.filter((entry) => getQueueEntryStatus(entry) === 'blocked');
    const mostRecent = blocked.reduce<SyncQueueEntry | null>(
      (latest, entry) =>
        latest === null || (entry.blockedAt ?? 0) > (latest.blockedAt ?? 0) ? entry : latest,
      null
    );

    return {
      pendingCount: entries.filter((entry) => getQueueEntryStatus(entry) === 'pending').length,
      blockedCount: blocked.length,
      blockedReason: mostRecent?.lastError ?? null,
    };
  });
}

/**
 * Reason the most recently blocked queue entry failed.
 *
 * Blocked entries already record `lastError`, but nothing surfaced it, so a
 * blocked banner told the user a count and nothing else — and the retry button
 * cannot clear a deterministic failure. Showing the reason is what makes the
 * state diagnosable without opening IndexedDB by hand.
 */
export async function getBlockedSyncReason(userId: string): Promise<string | null> {
  const { blockedReason } = await getSyncQueueSnapshot(userId);
  return blockedReason;
}

export async function getPendingSyncCount(userId: string): Promise<number> {
  const { pendingCount } = await getSyncQueueCounts(userId);
  return pendingCount;
}

export async function getBlockedSyncCount(userId: string): Promise<number> {
  const { blockedCount } = await getSyncQueueCounts(userId);
  return blockedCount;
}

// ============================================
// REALTIME SYNC HELPERS
// These functions handle server->local updates from realtime subscriptions
// They don't queue sync operations since data comes from server
// ============================================

/** Note writes waiting in the queue, blocked ones included. */
function queuedNoteWrites(userId: string, noteId: string): Promise<SyncQueueEntry[]> {
  return getOfflineDb(userId).syncQueue
    .where('entityId')
    .equals(noteId)
    .and((entry) => entry.entityType === 'note')
    .toArray();
}

/**
 * Whether this device holds words of the note that the server has not confirmed. A waiting
 * pin, fade or restore carries none.
 */
function hasUnsentWords(note: LocalNote, queued: SyncQueueEntry[]): boolean {
  return note.syncStatus === 'conflict' ||
    queued.some((entry) => entry.operation === 'create' || entry.operation === 'update') ||
    (note.syncStatus === 'pending' && note.contentHash !== note.confirmedContentHash);
}

/**
 * Insert or update a note from server (realtime subscription)
 * Does NOT queue sync operation since this is server->local
 *
 * Uses server timestamp for lastSyncedAt to maintain consistent clock domain
 * with conflict detection (avoids false conflicts from client/server clock skew).
 *
 * Returns whether the row was written. It is never written over unsent words, however new
 * it is: `lastSyncedAt` would move past the other device's edit, and the push would then
 * overwrite that edit with no conflict. Left alone, the push raises the conflict. Over a
 * waiting pin, fade or restore it is written when newer. The read and the write are one
 * transaction, so a save cannot land between them.
 *
 * A caller must not show a row this did not write: the screen would then hold older text
 * than IndexedDB, and the open Editor would replace the writer's words with it.
 */
export async function upsertNoteFromServer(
  userId: string,
  note: Note
): Promise<boolean> {
  assertLaunchEncryptedAppNote(note, note.id, 'to persist server note');

  const db = getOfflineDb(userId);
  // Use server timestamp to keep all sync comparisons in same clock domain
  const serverTime = (note.serverUpdatedAt ?? note.updatedAt).getTime();
  const serverFields = {
    title: '',
    content: '',
    pinned: note.pinned,
    deletedAt: note.deletedAt?.getTime() ?? null,
    updatedAt: note.updatedAt.getTime(),
    serverUpdatedAt: serverTime,
    lastSyncedAt: serverTime,
    encryptedPayload: note.encryptedPayload ?? null,
    encryptionIv: note.encryptionIv ?? null,
    encryptionVersion: note.encryptionVersion ?? null,
    contentHash: note.contentHash ?? null,
    confirmedContentHash: note.contentHash ?? null,
  };

  return db.transaction('rw', [db.notes, db.syncQueue], async () => {
    const existing = await db.notes.get(note.id);
    if (!existing) {
      await db.notes.add({
        ...serverFields,
        id: note.id,
        userId,
        createdAt: note.createdAt.getTime(),
        syncStatus: 'synced',
        localUpdatedAt: serverTime,
      });
      return true;
    }

    const queued = await queuedNoteWrites(userId, note.id);
    if (hasUnsentWords(existing, queued)) return false;

    const shouldUpdate = existing.syncStatus === 'synced' ||
      queued.length === 0 ||
      !existing.localUpdatedAt ||
      serverTime > existing.localUpdatedAt;
    if (!shouldUpdate) return false;

    await db.notes.update(note.id, {
      ...serverFields,
      syncStatus: queued.length > 0 ? existing.syncStatus : 'synced',
    });
    return true;
  });
}

export type RefusedSoftDeleteResult =
  | { conflict: false }
  | { conflict: true; localNote: LocalNote };

/**
 * Record a realtime soft delete that `upsertNoteFromServer` refused to write.
 *
 * The refusal means this device holds unsynced work. If that work is edits to a
 * note still in the library, another device faded it underneath them: the note is
 * marked `conflict` here, as `deleteNoteFromServer` does for a hard delete, and the
 * caller reports the conflict instead of hiding the note.
 *
 * It is not a conflict when this device already faded the note, or has its own fade or
 * restore queued: the row is then the echo of this device's fade (for example after
 * Undo), and the queued operation decides the server's state. Nor is it one when only a
 * pin is waiting: no words are at stake, and the pin's own echo brings the fade.
 */
export async function recordRefusedSoftDelete(
  userId: string,
  noteId: string
): Promise<RefusedSoftDeleteResult> {
  const db = getOfflineDb(userId);

  return db.transaction('rw', [db.notes, db.syncQueue], async () => {
    const existing = await db.notes.get(noteId);
    if (!existing || existing.deletedAt != null) {
      return { conflict: false };
    }

    const queued = await queuedNoteWrites(userId, noteId);
    const ownFadeOrRestoreQueued = queued.some(
      (entry) => entry.operation === 'soft_delete' || entry.operation === 'restore'
    );
    if (ownFadeOrRestoreQueued || !hasUnsentWords(existing, queued)) {
      return { conflict: false };
    }

    await db.notes.update(noteId, { syncStatus: 'conflict' });
    return { conflict: true, localNote: { ...existing, syncStatus: 'conflict' } };
  });
}

export type DeleteNoteFromServerResult =
  | { deleted: true }
  | {
      deleted: false;
      localNote: LocalNote;
    };

type HardDeleteConflictPersistenceError = Error & {
  reason?: 'missing_local_note';
};

/**
 * Apply a realtime server delete to IndexedDB.
 *
 * Clean notes are removed immediately. Notes with unsynced local work are
 * converted into conflicts so the app can offer recovery instead of silently
 * deleting the local draft.
 */
export async function deleteNoteFromServer(
  userId: string,
  noteId: string
): Promise<DeleteNoteFromServerResult> {
  const db = getOfflineDb(userId);
  const existing = await db.notes.get(noteId);

  if (!existing) {
    return { deleted: true };
  }

  const hasPendingNoteSync = await db.syncQueue
    .where('entityId')
    .equals(noteId)
    .and((entry) => entry.entityType === 'note')
    .count();

  if (existing.syncStatus !== 'synced' || hasPendingNoteSync > 0) {
    const conflictedNote: LocalNote = {
      ...existing,
      syncStatus: 'conflict',
    };

    try {
      const updated = await db.notes.update(noteId, { syncStatus: 'conflict' });
      if (updated === 0) {
        const error = new Error('Failed to mark hard-delete conflict in IndexedDB') as HardDeleteConflictPersistenceError;
        error.reason = 'missing_local_note';
        throw error;
      }
    } catch (error) {
      const persistenceError = error as HardDeleteConflictPersistenceError;
      reportReliabilityIssue({
        category: 'sync',
        message: 'Failed to persist hard-delete conflict state',
        level: 'warning',
        data: {
          noteId,
          userId,
          ...(persistenceError.reason ? { reason: persistenceError.reason } : {}),
        },
      }, error);
      throw error;
    }

    return { deleted: false, localNote: conflictedNote };
  }

  // Remove note and its tag associations
  await db.transaction('rw', [db.notes, db.noteTags], async () => {
    await db.notes.delete(noteId);
    await db.noteTags.where('noteId').equals(noteId).delete();
  });

  return { deleted: true };
}

/**
 * Insert or update a tag from server (realtime subscription)
 * Does NOT queue sync operation since this is server->local
 */
export async function upsertTagFromServer(
  userId: string,
  tag: Tag
): Promise<void> {
  const db = getOfflineDb(userId);
  // Use updatedAt when available (post-migration), fall back to createdAt (server-origin)
  const serverTime = (tag.updatedAt ?? tag.createdAt).getTime();

  const existing = await db.tags.get(tag.id);

  if (existing?.syncStatus === 'synced') {
    await db.tags.update(tag.id, {
      name: tag.name,
      color: tag.color,
      lastSyncedAt: serverTime,
      serverUpdatedAt: serverTime,
    });
  } else if (!existing) {
    // New tag from server
    const localTag: LocalTag = {
      id: tag.id,
      userId,
      name: tag.name,
      color: tag.color,
      createdAt: tag.createdAt.getTime(),
      syncStatus: 'synced',
      lastSyncedAt: serverTime,
      serverUpdatedAt: serverTime,
      localUpdatedAt: serverTime,
    };
    await db.tags.add(localTag);
  }
}

/**
 * Delete a tag from IndexedDB (realtime subscription - server delete)
 * Does NOT queue sync operation since this is server->local
 */
export async function deleteTagFromServer(
  userId: string,
  tagId: string
): Promise<void> {
  const db = getOfflineDb(userId);

  // Remove tag and its note associations
  await db.transaction('rw', [db.tags, db.noteTags], async () => {
    await db.tags.delete(tagId);
    await db.noteTags.where('tagId').equals(tagId).delete();
  });
}

// Re-export for convenience
export { getOfflineDb, hasOfflineDb };
