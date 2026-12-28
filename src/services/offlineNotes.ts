/**
 * Offline Notes Service
 *
 * Provides offline-first note operations using IndexedDB (Dexie.js).
 * All writes go to IndexedDB first (optimistic), then queue for sync.
 * The sync engine (Phase 3) will process the queue when online.
 */

import { ownTable, fetchAllPaginated } from '../lib/supabase';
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
import { movePullMark, readPullMark } from './pullMarks';
import { withCrossTabSyncLock } from './syncLock';
import { dbNoteToLocal, dbTagToLocal } from './serverRows';
import {
  deletedServerVersion,
  hasUnsentWords,
  liveServerVersion,
  markNoteInConflict,
  queuedNoteWrites,
  removeStoredConflict,
  storedConflict,
  updateStoredConflict,
} from './noteConflicts';
import type { HardDeletedServerNoteVersion, NoteConflictServerVersion, ServerNoteVersion } from './syncEngine';
import type { Note, Tag, TagColor } from '../types';
import type { DbNote, DbTag } from '../types/database';
import {
  addReliabilityBreadcrumb as addHydrationBreadcrumb,
  reportReliabilityIssue,
} from '../utils/reliabilityTelemetry';
import { assertLaunchEncryptedAppNote } from '../utils/noteEncryptionInvariant';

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

type LinkKey = `${string}:${string}`;
const linkKey = (link: { noteId: string; tagId: string }): LinkKey => `${link.noteId}:${link.tagId}`;

/** What the store held before a download read anything. Times are `lastSyncedAt`. */
interface StoreBefore {
  startedAt: number;
  notes: Map<string, number | null>;
  tags: Map<string, number | null>;
  links: Set<LinkKey>;
  noteMark: number;
  tagMark: number;
}

interface Download {
  notes: LocalNote[];
  tags: LocalTag[];
  links: { noteId: string; tagId: string }[];
}

function stopIfAborted(signal: AbortSignal | undefined): void {
  if (signal?.aborted) throw new Error('Hydration stopped');
}

async function readStoreBefore(userId: string): Promise<StoreBefore> {
  const db = getOfflineDb(userId);
  return db.transaction('r', [db.notes, db.tags, db.noteTags, db.meta], async () => ({
    startedAt: Date.now(),
    notes: new Map((await db.notes.toArray()).map((note) => [note.id, note.lastSyncedAt])),
    tags: new Map((await db.tags.toArray()).map((tag) => [tag.id, tag.lastSyncedAt])),
    links: new Set((await db.noteTags.toArray()).map(linkKey)),
    noteMark: await readPullMark(userId, 'notes'),
    tagMark: await readPullMark(userId, 'tags'),
  }));
}

/**
 * Sort downloaded notes or tags against what is here now, by the rules of a pull.
 *
 * - Over unsent work, or under a delete that waits, nothing is stored.
 * - A row older than the version here is not stored (`isOlderThanStored`).
 * - A row that is not here is stored, unless it went away during the download: it was here
 *   before, or a pull has read past it since and would have stored it.
 * - A row the server did not list is removed only when it was here before, at this version.
 *   Anything else reached this device after the list was read.
 *
 * A row wrongly passed over is not lost: every pull looks for rows this device lacks.
 */
function sortDownload<Row extends LocalNote | LocalTag>(
  rows: Row[],
  here: Row[],
  heldBefore: ReadonlyMap<string, number | null>,
  queued: ReadonlySet<string>,
  pulledTo: number
): { store: Row[]; remove: string[]; oldestLeft: number } {
  const local = new Map(here.map((row) => [row.id, row]));
  const listed = new Set(rows.map((row) => row.id));
  const store: Row[] = [];
  let oldestLeft = Infinity;

  for (const row of rows) {
    const stored = local.get(row.id);
    const time = row.lastSyncedAt!;
    if (!stored) {
      if (!queued.has(row.id) && !heldBefore.has(row.id) && time > pulledTo) store.push(row);
    } else if (stored.syncStatus !== 'synced' || queued.has(row.id)) {
      oldestLeft = Math.min(oldestLeft, time);
    } else if (!isOlderThanStored(time, stored)) {
      store.push(row);
    }
  }

  const remove = here
    .filter((row) => row.syncStatus === 'synced' && !listed.has(row.id) && !queued.has(row.id) &&
      heldBefore.has(row.id) && heldBefore.get(row.id) === row.lastSyncedAt)
    .map((row) => row.id);
  return { store, remove, oldestLeft };
}

/** Merge a finished download into the store. Call under the sync lock, in one transaction. */
async function mergeDownload(
  userId: string,
  download: Download,
  before: StoreBefore,
  signal: AbortSignal | undefined
): Promise<void> {
  stopIfAborted(signal);
  const db = getOfflineDb(userId);
  const queue = await db.syncQueue.toArray();
  const queued = (type: SyncQueueEntry['entityType']) =>
    new Set(queue.filter((entry) => entry.entityType === type).map((entry) => entry.entityId));
  stopIfAborted(signal);
  const noteMark = await readPullMark(userId, 'notes');
  stopIfAborted(signal);
  const tagMark = await readPullMark(userId, 'tags');
  const notesPulled = noteMark !== before.noteMark;
  const tagsPulled = tagMark !== before.tagMark;

  const notes = sortDownload(
    download.notes, await db.notes.toArray(), before.notes, queued('note'), notesPulled ? noteMark : -Infinity
  );
  const tags = sortDownload(
    download.tags, await db.tags.toArray(), before.tags, queued('tag'), tagsPulled ? tagMark : -Infinity
  );
  if (notes.remove.length > 0) await db.notes.bulkDelete(notes.remove);
  if (tags.remove.length > 0) await db.tags.bulkDelete(tags.remove);
  if (notes.store.length > 0) await db.notes.bulkPut(notes.store);
  if (tags.store.length > 0) await db.tags.bulkPut(tags.store);

  // Links have no time to compare. A pull that ended during the download has read them later.
  if (!notesPulled && !tagsPulled) {
    await mergeDownloadedLinks(db, download.links, before, queued('noteTag'));
  }

  // The first pull asks only for what came after. The marks never pass a row left alone.
  stopIfAborted(signal);
  await movePullMark(userId, 'notes', download.notes.map((note) => note.lastSyncedAt!), notes.oldestLeft);
  stopIfAborted(signal);
  await movePullMark(userId, 'tags', download.tags.map((tag) => tag.lastSyncedAt!), tags.oldestLeft);

  const now = Date.now();
  await db.meta.put({
    key: HYDRATION_META_KEY,
    status: 'complete',
    lastHydratedAt: now,
    cacheSchemaVersion: OFFLINE_CACHE_SCHEMA_VERSION,
    updatedAt: now,
  });
}

/** As `reconcileNoteTags`, and a link removed here during the download does not come back. */
async function mergeDownloadedLinks(
  db: ReturnType<typeof getOfflineDb>,
  links: Download['links'],
  before: StoreBefore,
  queued: ReadonlySet<string>
): Promise<void> {
  const here = new Map((await db.noteTags.toArray()).map((link) => [linkKey(link), link]));
  const noteIds = new Set(await db.notes.toCollection().primaryKeys());
  const listed = new Set(links.map(linkKey));
  const lastSyncedAt = Date.now();

  const store = links
    .filter((link) => {
      const key = linkKey(link);
      return !queued.has(key) && noteIds.has(link.noteId) && (here.has(key) || !before.links.has(key));
    })
    .map((link): LocalNoteTag => ({ ...link, syncStatus: 'synced', lastSyncedAt }));
  const remove = [...here.values()]
    .filter((link) => link.syncStatus === 'synced' && !listed.has(linkKey(link)) && !queued.has(linkKey(link)) &&
      before.links.has(linkKey(link)) && (link.lastSyncedAt ?? 0) < before.startedAt)
    .map((link): [string, string] => [link.noteId, link.tagId]);
  if (store.length > 0) await db.noteTags.bulkPut(store);
  if (remove.length > 0) await db.noteTags.bulkDelete(remove);
}

/**
 * Fill IndexedDB from the server: the first download on a device, and any later one.
 *
 * The app waits a limited time for it and then opens (`AuthContext`), so a slow one ends
 * beside the reader's own changes, live updates and syncs. What it read can be old by then,
 * so it is merged by a pull's rules (`mergeDownload`). The merge takes the sync lock, so no
 * pull is half done around it. The download itself does not: a stuck one must not stop syncing.
 *
 * Abort `signal` when the reader signs out or the user changes. Nothing is written after that,
 * because opening the store again would bring back a deleted one, or close the new user's.
 */
export async function hydrateFromServer(userId: string, signal?: AbortSignal): Promise<void> {
  if (signal?.aborted) return;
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

  try {
    stopIfAborted(signal);
    await setHydrationMeta(userId, 'in_progress');
    addHydrationBreadcrumb({
      category: 'hydration',
      message: 'Hydration started',
    });

    stopIfAborted(signal);
    const before = await readStoreBefore(userId);

    // Every read is paged: the server caps a reply at 1,000 rows, and a short listing
    // here both leaves notes off this device and prunes the synced copies it lacks.
    // A failed page therefore throws before anything is written.
    const { data: notesData, error: notesError } = await fetchAllPaginated(() =>
      ownTable(userId, 'notes').select('*')
    );

    if (notesError) {
      console.error('Error fetching notes for hydration:', notesError);
      throw notesError;
    }

    const { data: tagsData, error: tagsError } = await fetchAllPaginated(() =>
      ownTable(userId, 'tags').select('*')
    );

    if (tagsError) {
      console.error('Error fetching tags for hydration:', tagsError);
      throw tagsError;
    }

    const noteTagsData = await fetchNoteTagRows(userId);

    const download: Download = {
      notes: notesData.map((note) => dbNoteToLocal(note as DbNote, userId)),
      tags: tagsData.map((tag) => dbTagToLocal(tag as DbTag, userId)),
      links: noteTagsData.map((link) => ({ noteId: link.note_id, tagId: link.tag_id })),
    };

    await withCrossTabSyncLock(userId, async () => {
      stopIfAborted(signal);
      // An async function, not one that returns a promise: Dexie ends that one's transaction early.
      await db.transaction('rw', [db.notes, db.tags, db.noteTags, db.syncQueue, db.meta], async () => {
        await mergeDownload(userId, download, before, signal);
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
    if (signal?.aborted) return;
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
 * Change a note's pin or faded state and queue it, together. The words are not touched, so a
 * note in conflict stays in conflict: only the reader's choice ends that.
 */
async function changeNoteMetadata(
  userId: string,
  noteId: string,
  changes: Partial<Pick<LocalNote, 'pinned' | 'deletedAt'>>,
  operation: 'pin' | 'soft_delete' | 'restore',
  payload: unknown
): Promise<void> {
  const db = getOfflineDb(userId);
  const now = Date.now();

  await db.transaction('rw', [db.notes, db.syncQueue], async () => {
    const existing = await db.notes.get(noteId);
    if (!existing) {
      throw new Error(`Note ${noteId} not found in offline database`);
    }

    await db.notes.update(noteId, {
      ...changes,
      updatedAt: now,
      localUpdatedAt: now,
      syncStatus: existing.syncStatus === 'conflict' ? 'conflict' : 'pending',
    });
    await queueSyncOperation(userId, operation, 'note', noteId, payload);
  });
}

/**
 * Soft-delete a note offline (move to Faded Notes)
 */
export function softDeleteNoteOffline(userId: string, noteId: string): Promise<void> {
  const now = Date.now();
  return changeNoteMetadata(userId, noteId, { deletedAt: now }, 'soft_delete', {
    deletedAt: new Date(now).toISOString(),
  });
}

/**
 * Restore a soft-deleted note offline
 */
export function restoreNoteOffline(userId: string, noteId: string): Promise<void> {
  return changeNoteMetadata(userId, noteId, { deletedAt: null }, 'restore', {});
}

/**
 * Permanently delete a note offline.
 *
 * Returns false, and changes nothing, while the note is in conflict: the version another
 * device wrote would go too, and the reader may not have seen it. They choose first.
 */
export async function permanentDeleteNoteOffline(
  userId: string,
  noteId: string
): Promise<boolean> {
  const db = getOfflineDb(userId);

  return db.transaction('rw', [db.notes, db.noteTags, db.syncQueue, db.conflicts], async () => {
    if ((await db.notes.get(noteId))?.syncStatus === 'conflict') return false;

    // Remove note
    await db.notes.delete(noteId);
    // A record left by a conflict that has since ended.
    await removeStoredConflict(userId, noteId);

    // Remove related note-tag relationships
    await db.noteTags.where('noteId').equals(noteId).delete();

    // Remove any queued sync operations for this note, and for its tag links, which are
    // queued as `noteId:tagId`. The server refuses a link to a note that is gone.
    await db.syncQueue
      .filter((entry) => entry.entityId === noteId || isTagLinkOf(entry, { noteId }))
      .delete();

    // Queue for sync (server delete), with the rest: a pull must not find the note gone here
    // and no delete waiting, or it would bring the note back.
    await queueSyncOperation(userId, 'delete', 'note', noteId, {});
    return true;
  });
}

/**
 * Toggle pin status offline
 */
export function toggleNotePinOffline(userId: string, noteId: string, pinned: boolean): Promise<void> {
  return changeNoteMetadata(userId, noteId, { pinned }, 'pin', { pinned });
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

/**
 * Whether a server row is older than the version stored here, as when it arrives
 * late. Both times are the server's, so this device's clock does not matter. An equal time is
 * not older: it is the same version, or another write in the same millisecond. A missing time
 * proves nothing, so the row counts as new.
 */
function isOlderThanStored(serverTime: number, stored: Pick<LocalNote, 'lastSyncedAt'>): boolean {
  return serverTime < (stored.lastSyncedAt ?? 0);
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
 * waiting pin, fade or restore it is written when newer. Nor is it written when it is older
 * than the version here: the words would go back, and the next save would replace the newer
 * ones on the server. The read and the write are one transaction, so a save cannot land
 * between them.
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

  return db.transaction('rw', [db.notes, db.syncQueue, db.conflicts], async () => {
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
    if (hasUnsentWords(existing, queued)) {
      // The pull may never read this row again, so a waiting conflict takes it now.
      if (existing.syncStatus === 'conflict') await updateStoredConflict(userId, liveServerVersion(note));
      return false;
    }
    if (isOlderThanStored(serverTime, existing)) return false;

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
  | { conflict: true; localNote: LocalNote; quiet?: boolean };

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
 * pin is waiting: no words are at stake, and the pin's own echo brings the fade. Nor is a
 * fade that arrives late, older than the version here or than the one a conflict holds.
 */
export async function recordRefusedSoftDelete(
  userId: string,
  serverVersion: ServerNoteVersion
): Promise<RefusedSoftDeleteResult> {
  const db = getOfflineDb(userId);
  const noteId = serverVersion.id;

  return db.transaction('rw', [db.notes, db.syncQueue, db.conflicts], async () => {
    const existing = await db.notes.get(noteId);
    const serverTime = Date.parse(serverVersion.updated_at);
    if (!existing || existing.deletedAt != null || isOlderThanStored(serverTime, existing)) {
      return { conflict: false };
    }
    if (existing.syncStatus === 'conflict') {
      const held = (await storedConflict(userId, noteId))?.serverVersion as NoteConflictServerVersion | undefined;
      if (held && !held.hard_deleted && serverTime < Date.parse(held.updated_at)) return { conflict: false };
    }

    const queued = await queuedNoteWrites(userId, noteId);
    const ownFadeOrRestoreQueued = queued.some(
      (entry) => entry.operation === 'soft_delete' || entry.operation === 'restore'
    );
    if (ownFadeOrRestoreQueued || !hasUnsentWords(existing, queued)) {
      return { conflict: false };
    }

    const marked = await markNoteInConflict(userId, noteId, serverVersion);
    return marked ? { conflict: true, ...marked } : { conflict: false };
  });
}

export type DeleteNoteFromServerResult =
  | { deleted: true }
  | {
      deleted: false;
      localNote: LocalNote;
      serverVersion: HardDeletedServerNoteVersion;
      /** The reader already pressed "Not now" on this note's conflict. */
      quiet?: boolean;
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
    const serverVersion = deletedServerVersion(existing);

    try {
      const marked = await markNoteInConflict(userId, noteId, serverVersion);
      if (!marked) {
        const error = new Error('Failed to mark hard-delete conflict in IndexedDB') as HardDeleteConflictPersistenceError;
        error.reason = 'missing_local_note';
        throw error;
      }
      return { deleted: false, serverVersion, ...marked };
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
