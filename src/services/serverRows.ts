/** Server rows as this device stores them, for a hydration and a pull. */
import type { LocalNote, LocalTag } from '../lib/offlineDb';
import type { DbNote, DbTag } from '../types/database';
import { assertLaunchEncryptedDbNote } from '../utils/noteEncryptionInvariant';

/** A note as the server has it. Refuses a row that is not encrypted. */
export function dbNoteToLocal(dbNote: DbNote, userId: string): LocalNote {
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

export function dbTagToLocal(dbTag: DbTag, userId: string): LocalTag {
  const serverTime = new Date(dbTag.updated_at ?? dbTag.created_at).getTime();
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
