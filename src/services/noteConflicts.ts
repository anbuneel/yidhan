/**
 * Conflicts that wait for the reader.
 *
 * A conflict is stored in IndexedDB until it is resolved, so "Not now", a failed attempt or
 * a reload cannot lose it. The note keeps `syncStatus: 'conflict'` for as long. The record
 * holds the server's version, as ciphertext; this device's version is the note itself. What
 * happened on the other device is read from it: `hard_deleted` for a permanent delete,
 * `deleted_at` for a fade, neither for an edit.
 */
import { getOfflineDb, type ConflictRecord, type LocalNote, type SyncQueueEntry } from '../lib/offlineDb';
import type { Note } from '../types';
import type {
  HardDeletedServerNoteVersion,
  NoteConflictInfo,
  NoteConflictServerVersion,
  ServerNoteVersion,
} from './syncEngine';

/** A note that another device deleted for good, as a conflict's server version. */
export function deletedServerVersion(note: LocalNote): HardDeletedServerNoteVersion {
  return {
    id: note.id,
    user_id: note.userId,
    title: '',
    content: '',
    pinned: note.pinned,
    deleted_at: new Date().toISOString(),
    created_at: new Date(note.createdAt).toISOString(),
    display_updated_at: new Date(note.updatedAt).toISOString(),
    updated_at: new Date(note.serverUpdatedAt ?? Date.now()).toISOString(),
    encrypted_payload: note.encryptedPayload ?? null,
    encryption_iv: note.encryptionIv ?? null,
    encryption_version: note.encryptionVersion ?? null,
    content_hash: note.contentHash ?? null,
    hard_deleted: true as const,
  };
}

/** A row that arrived by realtime, as a conflict's server version. */
export function liveServerVersion(note: Note): ServerNoteVersion {
  return {
    id: note.id,
    title: '',
    content: '',
    pinned: note.pinned,
    deleted_at: note.deletedAt?.toISOString() ?? null,
    created_at: note.createdAt.toISOString(),
    display_updated_at: note.updatedAt.toISOString(),
    updated_at: (note.serverUpdatedAt ?? note.updatedAt).toISOString(),
    encrypted_payload: note.encryptedPayload ?? null,
    encryption_iv: note.encryptionIv ?? null,
    encryption_version: note.encryptionVersion ?? null,
    content_hash: note.contentHash ?? null,
  };
}

/** Note writes waiting in the queue, blocked ones included. */
export function queuedNoteWrites(userId: string, noteId: string): Promise<SyncQueueEntry[]> {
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
export function hasUnsentWords(note: LocalNote, queued: SyncQueueEntry[]): boolean {
  return note.syncStatus === 'conflict' ||
    queued.some((entry) => entry.operation === 'create' || entry.operation === 'update') ||
    (note.syncStatus === 'pending' && note.contentHash !== note.confirmedContentHash);
}

export function storedConflict(userId: string, noteId: string): Promise<ConflictRecord | undefined> {
  return getOfflineDb(userId).conflicts.where('entityId').equals(noteId).first();
}

/**
 * Mark a note as in conflict and store the server's version, together. A conflict already
 * stored is replaced, and stays quiet if the reader pressed "Not now" on it: `quiet` then
 * tells the caller not to open the screen. Null when the note is gone from this device.
 */
export async function markNoteInConflict(
  userId: string,
  noteId: string,
  serverVersion: NoteConflictServerVersion
): Promise<{ localNote: LocalNote; quiet: boolean } | null> {
  const db = getOfflineDb(userId);
  return db.transaction('rw', [db.notes, db.conflicts], async () => {
    const note = await db.notes.get(noteId);
    if (!note) return null;

    // A record left by a conflict that has since ended says nothing about this one.
    const open = note.syncStatus === 'conflict' ? await storedConflict(userId, noteId) : undefined;
    const quiet = open?.dismissed === true;
    await db.conflicts.where('entityId').equals(noteId).delete();
    await db.conflicts.add({
      entityType: 'note',
      entityId: noteId,
      serverVersion,
      detectedAt: open?.detectedAt ?? Date.now(),
      dismissed: quiet,
      ...(open?.copies && { copies: open.copies }),
    });
    await db.notes.update(noteId, { syncStatus: 'conflict' });
    return { localNote: { ...note, syncStatus: 'conflict' }, quiet };
  });
}

/** Keep a stored conflict on the server's newest version. Does not open the screen. */
export async function updateStoredConflict(
  userId: string,
  serverVersion: NoteConflictServerVersion
): Promise<void> {
  await getOfflineDb(userId).conflicts.where('entityId').equals(serverVersion.id).modify((record: ConflictRecord) => {
    const stored = record.serverVersion as NoteConflictServerVersion;
    if (stored.hard_deleted || Date.parse(serverVersion.updated_at) >= Date.parse(stored.updated_at)) {
      record.serverVersion = serverVersion;
    }
  });
}

/** "Not now": keep the conflict, but do not open the screen when a sync finds it again. */
export async function dismissStoredConflict(userId: string, noteId: string): Promise<void> {
  await getOfflineDb(userId).conflicts.where('entityId').equals(noteId).modify({ dismissed: true });
}

/** Call inside a transaction that includes `conflicts`, as the note stops being in conflict. */
export async function removeStoredConflict(userId: string, noteId: string): Promise<void> {
  await getOfflineDb(userId).conflicts.where('entityId').equals(noteId).delete();
}

/**
 * Choose the id of the new note that keeps the version with this `iv`, and store it with the
 * conflict **before** the note is written, so no failure or reload can separate the two.
 * Null when an earlier attempt already made that note and it is still here. A copy the reader
 * has deleted gets a new id, so the version is kept again.
 */
export function newConflictCopyId(
  userId: string,
  noteId: string,
  iv: string,
  serverVersion: NoteConflictServerVersion
): Promise<string | null> {
  const db = getOfflineDb(userId);
  return db.transaction('rw', [db.notes, db.conflicts], async () => {
    const record = await storedConflict(userId, noteId);
    const earlier = record?.copies?.[iv];
    if (earlier && await db.notes.get(earlier)) return null;
    const copyId = crypto.randomUUID();
    const copies = { ...record?.copies, [iv]: copyId };
    if (record) {
      await db.conflicts.where('entityId').equals(noteId).modify({ copies });
    } else {
      await db.conflicts.add({
        entityType: 'note', entityId: noteId, serverVersion, detectedAt: Date.now(), dismissed: false, copies,
      });
    }
    return copyId;
  });
}

/**
 * The conflicts to show, oldest first, for every note or for one. This device's version is
 * read from the note now, so words written after "Not now" are in it. Records of conflicts
 * that ended some other way are removed.
 */
export async function conflictsToOffer(userId: string, noteId?: string): Promise<NoteConflictInfo[]> {
  const db = getOfflineDb(userId);
  return db.transaction('rw', [db.notes, db.conflicts], async () => {
    const records = noteId === undefined
      ? await db.conflicts.orderBy('detectedAt').toArray()
      : await db.conflicts.where('entityId').equals(noteId).toArray();

    const offered: NoteConflictInfo[] = [];
    for (const record of records) {
      const localVersion = await db.notes.get(record.entityId);
      if (localVersion?.syncStatus !== 'conflict') {
        await db.conflicts.delete(record.id!);
        continue;
      }
      offered.push({
        entityType: 'note',
        entityId: record.entityId,
        localVersion,
        serverVersion: record.serverVersion as NoteConflictServerVersion,
      });
    }
    return offered;
  });
}
