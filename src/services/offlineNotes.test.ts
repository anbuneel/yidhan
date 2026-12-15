/**
 * offlineNotes.test.ts — Phase 1 Offline/Encrypted Data Pipeline
 *
 * Tests offline-aware CRUD operations + sync queue management.
 * Every user action (create/update/delete/pin/tag) flows through this layer
 * before reaching the sync engine → Supabase.
 *
 * Uses fake-indexeddb for Dexie. Supabase is mocked at module level
 * (only needed for hydrateFromServer).
 */

import 'fake-indexeddb/auto';
import { seedOfflineNote } from '../test/seedOfflineNote';
import { describe, it, expect, vi, beforeEach, afterAll } from 'vitest';
import Dexie from 'dexie';

// Mock Supabase before importing offlineNotes (it imports supabase at module level).
// The mock throws by default — offline-only tests should never hit Supabase.
// Tests that exercise server paths (e.g. hydrateFromServer) must override per-test.
vi.mock('../lib/supabase', () => ({
  supabase: {
    from: vi.fn().mockImplementation((table: string) => {
      throw new Error(`Unexpected Supabase call to table "${table}" in offline-only test`);
    }),
  },
  // fetchAllPaginated is a safety net — returns empty data to prevent unintended
  // server fetches. Override in tests that exercise hydrateFromServer.
  fetchAllPaginated: vi.fn().mockResolvedValue({ data: [], error: null }),
}));

import {
  clearQueuedNoteCreates,
  getBlockedSyncReason,
  getSyncQueueSnapshot,
} from './offlineNotes';
import { getOfflineDb, type LocalTag } from '../lib/offlineDb';
import { supabase } from '../lib/supabase';

const TEST_USER_ID = 'test-user-offline-notes';

function encryptedNoteFields(seed: string) {
  return {
    encryptedPayload: `ciphertext-${seed}`,
    encryptionIv: `iv-${seed}`,
    encryptionVersion: 1,
    contentHash: `hash-${seed}`,
  };
}

/** Seed a synced tag in IndexedDB with minimal boilerplate */
async function seedTag(id: string, name: string, color: string): Promise<void> {
  const db = getOfflineDb(TEST_USER_ID);
  const now = Date.now();
  const tag: LocalTag = {
    id,
    userId: TEST_USER_ID,
    name,
    color,
    createdAt: now,
    syncStatus: 'synced',
    lastSyncedAt: now,
    serverUpdatedAt: now,
    localUpdatedAt: now,
  };
  await db.tags.add(tag);
}

describe('offlineNotes', () => {
  beforeEach(async () => {
    const db = getOfflineDb(TEST_USER_ID);
    await db.notes.clear();
    await db.syncQueue.clear();
    await db.noteTags.clear();
    await db.tags.clear();
    await db.conflicts.clear();
  });

  afterAll(async () => {
    const db = getOfflineDb(TEST_USER_ID);
    db.close();
    await Dexie.delete(db.name);
  });

  // ──────────────────────────────────────────────────
  // softDeleteNoteOffline / restoreNoteOffline
  // ──────────────────────────────────────────────────

  describe('softDeleteNoteOffline', () => {
    it('should set deletedAt timestamp on the note', async () => {
      const { softDeleteNoteOffline } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'To Delete', '<p>Bye</p>');
      await softDeleteNoteOffline(TEST_USER_ID, note.id);

      const db = getOfflineDb(TEST_USER_ID);
      const stored = await db.notes.get(note.id);

      expect(stored!.deletedAt).toBeTruthy();
      expect(stored!.syncStatus).toBe('pending');
    });

    it('should queue a soft_delete sync operation', async () => {
      const { softDeleteNoteOffline } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'Del', '<p>D</p>');
      await softDeleteNoteOffline(TEST_USER_ID, note.id);

      const db = getOfflineDb(TEST_USER_ID);
      const queue = await db.syncQueue.toArray();
      const deleteOps = queue.filter((e) => e.operation === 'soft_delete');

      expect(deleteOps).toHaveLength(1);
      expect(deleteOps[0].entityId).toBe(note.id);
    });
  });

  describe('restoreNoteOffline', () => {
    it('should clear deletedAt and queue restore operation', async () => {
      const { softDeleteNoteOffline, restoreNoteOffline } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'Restore Me', '<p>R</p>');
      await softDeleteNoteOffline(TEST_USER_ID, note.id);
      await restoreNoteOffline(TEST_USER_ID, note.id);

      const db = getOfflineDb(TEST_USER_ID);
      const stored = await db.notes.get(note.id);

      expect(stored!.deletedAt).toBeNull();

      const queue = await db.syncQueue.toArray();
      const restoreOps = queue.filter((e) => e.operation === 'restore');
      expect(restoreOps).toHaveLength(1);
    });
  });

  // ──────────────────────────────────────────────────
  // permanentDeleteNoteOffline
  // ──────────────────────────────────────────────────

  describe('permanentDeleteNoteOffline', () => {
    it('should remove note from IndexedDB and clean up associations', async () => {
      const { permanentDeleteNoteOffline } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'Gone', '<p>G</p>');

      // Add a tag association
      const db = getOfflineDb(TEST_USER_ID);
      await db.noteTags.add({ noteId: note.id, tagId: 'tag-1', syncStatus: 'pending', lastSyncedAt: null });

      await permanentDeleteNoteOffline(TEST_USER_ID, note.id);

      const stored = await db.notes.get(note.id);
      expect(stored).toBeUndefined();

      const noteTags = await db.noteTags.where('noteId').equals(note.id).toArray();
      expect(noteTags).toHaveLength(0);
    });

    it('should queue a delete sync operation', async () => {
      const { permanentDeleteNoteOffline } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'Perm Del', '<p>D</p>');
      await permanentDeleteNoteOffline(TEST_USER_ID, note.id);

      const db = getOfflineDb(TEST_USER_ID);
      const queue = await db.syncQueue.toArray();
      const deleteOps = queue.filter((e) => e.operation === 'delete' && e.entityId === note.id);

      expect(deleteOps).toHaveLength(1);
    });
  });

  describe('removeFadedNotesAfterServerEmpty', () => {
    it('removes local faded records without queueing duplicate server deletes', async () => {
      const { softDeleteNoteOffline, removeFadedNotesAfterServerEmpty } = await import('./offlineNotes');
      const active = await seedOfflineNote(TEST_USER_ID, 'Keep', '<p>Active</p>');
      const faded = await seedOfflineNote(TEST_USER_ID, 'Release', '<p>Faded</p>');
      await softDeleteNoteOffline(TEST_USER_ID, faded.id);

      const db = getOfflineDb(TEST_USER_ID);
      await db.noteTags.add({ noteId: faded.id, tagId: 'tag-1', syncStatus: 'pending', lastSyncedAt: null });

      await removeFadedNotesAfterServerEmpty(TEST_USER_ID);

      expect(await db.notes.get(active.id)).toBeDefined();
      expect(await db.notes.get(faded.id)).toBeUndefined();
      expect(await db.noteTags.where('noteId').equals(faded.id).count()).toBe(0);
      expect(await db.syncQueue.where('entityId').equals(faded.id).count()).toBe(0);
    });
  });

  // ──────────────────────────────────────────────────
  // toggleNotePinOffline
  // ──────────────────────────────────────────────────

  describe('toggleNotePinOffline', () => {
    it('should toggle pin status and queue sync', async () => {
      const { toggleNotePinOffline } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'Pin Me', '<p>P</p>');

      await toggleNotePinOffline(TEST_USER_ID, note.id, true);

      const db = getOfflineDb(TEST_USER_ID);
      const stored = await db.notes.get(note.id);
      expect(stored!.pinned).toBe(true);

      const queue = await db.syncQueue.toArray();
      const pinOps = queue.filter((e) => e.operation === 'pin');
      expect(pinOps).toHaveLength(1);
    });
  });

  // ──────────────────────────────────────────────────
  // fetchNotesOffline
  // ──────────────────────────────────────────────────

  describe('fetchNotesOffline', () => {
    it('should return only active notes (not soft-deleted)', async () => {
      const { softDeleteNoteOffline, fetchNotesOffline } = await import('./offlineNotes');

      await seedOfflineNote(TEST_USER_ID, 'Active', '<p>A</p>');
      const toDelete = await seedOfflineNote(TEST_USER_ID, 'Deleted', '<p>D</p>');
      await softDeleteNoteOffline(TEST_USER_ID, toDelete.id);

      const notes = await fetchNotesOffline(TEST_USER_ID);

      expect(notes).toHaveLength(1);
      expect(notes[0].title).toBe('Active');
    });

    it('should sort pinned notes first, then by updatedAt descending', async () => {
      const { toggleNotePinOffline, fetchNotesOffline } = await import('./offlineNotes');

      const note1 = await seedOfflineNote(TEST_USER_ID, 'Older', '<p>1</p>');
      // Wait a tick so timestamps differ
      await new Promise((r) => setTimeout(r, 10));
      await seedOfflineNote(TEST_USER_ID, 'Newer', '<p>2</p>');
      await toggleNotePinOffline(TEST_USER_ID, note1.id, true);

      const notes = await fetchNotesOffline(TEST_USER_ID);

      expect(notes[0].title).toBe('Older'); // pinned, comes first
      expect(notes[1].title).toBe('Newer'); // newer, second
    });

    it('should include tag associations', async () => {
      const { fetchNotesOffline } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'Tagged', '<p>T</p>');

      const db = getOfflineDb(TEST_USER_ID);
      await seedTag('tag-fetch-1', 'Important', 'terracotta');
      await db.noteTags.add({
        noteId: note.id,
        tagId: 'tag-fetch-1',
        syncStatus: 'synced',
        lastSyncedAt: Date.now(),
      });

      const notes = await fetchNotesOffline(TEST_USER_ID);

      expect(notes[0].tags).toHaveLength(1);
      expect(notes[0].tags[0].name).toBe('Important');
    });

    it('should apply tag filter with AND logic', async () => {
      const { addTagToNoteOffline, fetchNotesOffline } = await import('./offlineNotes');

      const note1 = await seedOfflineNote(TEST_USER_ID, 'HasBoth', '<p>B</p>');
      const note2 = await seedOfflineNote(TEST_USER_ID, 'HasOne', '<p>O</p>');

      await seedTag('tf-a', 'A', 'gold');
      await seedTag('tf-b', 'B', 'forest');

      await addTagToNoteOffline(TEST_USER_ID, note1.id, 'tf-a');
      await addTagToNoteOffline(TEST_USER_ID, note1.id, 'tf-b');
      await addTagToNoteOffline(TEST_USER_ID, note2.id, 'tf-a');

      // Filter by both tags (AND logic)
      const filtered = await fetchNotesOffline(TEST_USER_ID, ['tf-a', 'tf-b']);

      expect(filtered).toHaveLength(1);
      expect(filtered[0].title).toBe('HasBoth');
    });
  });

  // ──────────────────────────────────────────────────
  // fetchFadedNotesOffline
  // ──────────────────────────────────────────────────

  describe('fetchFadedNotesOffline', () => {
    it('should return only soft-deleted notes', async () => {
      const { softDeleteNoteOffline, fetchFadedNotesOffline } = await import('./offlineNotes');

      await seedOfflineNote(TEST_USER_ID, 'Active', '<p>A</p>');
      const faded = await seedOfflineNote(TEST_USER_ID, 'Faded', '<p>F</p>');
      await softDeleteNoteOffline(TEST_USER_ID, faded.id);

      const notes = await fetchFadedNotesOffline(TEST_USER_ID);

      expect(notes).toHaveLength(1);
      expect(notes[0].title).toBe('Faded');
      expect(notes[0].deletedAt).toBeTruthy();
    });
  });

  // ──────────────────────────────────────────────────
  // Tag association operations
  // ──────────────────────────────────────────────────

  describe('addTagToNoteOffline', () => {
    it('should create a note-tag association', async () => {
      const { addTagToNoteOffline } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'Tagged', '<p>T</p>');

      await seedTag('tag-assoc-1', 'Work', 'indigo');
      await addTagToNoteOffline(TEST_USER_ID, note.id, 'tag-assoc-1');

      const db = getOfflineDb(TEST_USER_ID);
      const associations = await db.noteTags.where('noteId').equals(note.id).toArray();
      expect(associations).toHaveLength(1);
      expect(associations[0].tagId).toBe('tag-assoc-1');
    });

    it('should not duplicate existing association', async () => {
      const { addTagToNoteOffline } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'Note', '<p>N</p>');

      await seedTag('tag-dup-1', 'Dup', 'stone');

      await addTagToNoteOffline(TEST_USER_ID, note.id, 'tag-dup-1');
      await addTagToNoteOffline(TEST_USER_ID, note.id, 'tag-dup-1');

      const db = getOfflineDb(TEST_USER_ID);
      const associations = await db.noteTags.where('noteId').equals(note.id).toArray();
      expect(associations).toHaveLength(1);
    });

    it('should queue add_tag sync operation', async () => {
      const { addTagToNoteOffline } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'N', '<p>N</p>');

      await seedTag('tag-q-1', 'Q', 'sage');
      await addTagToNoteOffline(TEST_USER_ID, note.id, 'tag-q-1');

      const db = getOfflineDb(TEST_USER_ID);
      const queue = await db.syncQueue.toArray();
      const addTagOps = queue.filter((e) => e.operation === 'add_tag');
      expect(addTagOps).toHaveLength(1);
    });

    it('preserves imported updatedAt when tagging imported notes', async () => {
      const { addTagToNoteOffline } = await import('./offlineNotes');
      const importedCreatedAt = new Date('2024-01-01T00:00:00Z');
      const importedUpdatedAt = new Date('2024-01-05T00:00:00Z');

      const note = await seedOfflineNote(TEST_USER_ID, 'Imported', '<p>Preserve me</p>');
      await getOfflineDb(TEST_USER_ID).notes.update(note.id, { createdAt: importedCreatedAt.getTime(), updatedAt: importedUpdatedAt.getTime() });

      await seedTag('tag-import-1', 'Imported', 'sage');
      await addTagToNoteOffline(TEST_USER_ID, note.id, 'tag-import-1', { preserveUpdatedAt: true });

      const db = getOfflineDb(TEST_USER_ID);
      const stored = await db.notes.get(note.id);
      expect(stored?.updatedAt).toBe(importedUpdatedAt.getTime());
    });
  });

  describe('removeTagFromNoteOffline', () => {
    it('should remove the note-tag association and queue sync', async () => {
      const { addTagToNoteOffline, removeTagFromNoteOffline } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'N', '<p>N</p>');

      await seedTag('tag-rm-1', 'Remove', 'plum');

      await addTagToNoteOffline(TEST_USER_ID, note.id, 'tag-rm-1');
      await removeTagFromNoteOffline(TEST_USER_ID, note.id, 'tag-rm-1');

      const db = getOfflineDb(TEST_USER_ID);
      const associations = await db.noteTags.where('noteId').equals(note.id).toArray();
      expect(associations).toHaveLength(0);

      const queue = await db.syncQueue.toArray();
      const removeOps = queue.filter((e) => e.operation === 'remove_tag');
      expect(removeOps).toHaveLength(1);
    });
  });

  // ──────────────────────────────────────────────────
  // Sync queue helpers
  // ──────────────────────────────────────────────────

  describe('getPendingSyncQueue', () => {
    it('should return entries in dependency order (creates first)', async () => {
      const { addTagToNoteOffline, getPendingSyncQueue } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'N', '<p>N</p>');

      await seedTag('tag-order-1', 'Order', 'clay');
      await addTagToNoteOffline(TEST_USER_ID, note.id, 'tag-order-1');

      const queue = await getPendingSyncQueue(TEST_USER_ID);

      // Creates should come before add_tag
      const createIdx = queue.findIndex((e) => e.operation === 'create');
      const addTagIdx = queue.findIndex((e) => e.operation === 'add_tag');
      expect(createIdx).toBeLessThan(addTagIdx);
    });

    it('should exclude blocked entries from automatic processing', async () => {
      const { getPendingSyncQueue } = await import('./offlineNotes');
      const db = getOfflineDb(TEST_USER_ID);

      await db.syncQueue.bulkAdd([
        {
          clientMutationId: 'pending-entry',
          operation: 'create',
          entityType: 'note',
          entityId: 'note-pending',
          payload: {},
          createdAt: 1,
          retryCount: 0,
          status: 'pending',
          lastError: null,
          lastAttemptAt: null,
          blockedAt: null,
          updatedAt: 1,
        },
        {
          clientMutationId: 'blocked-entry',
          operation: 'update',
          entityType: 'note',
          entityId: 'note-blocked',
          payload: {},
          createdAt: 2,
          retryCount: 5,
          status: 'blocked',
          lastError: 'needs retry',
          lastAttemptAt: 2,
          blockedAt: 2,
          updatedAt: 2,
        },
      ]);

      const queue = await getPendingSyncQueue(TEST_USER_ID);

      expect(queue).toHaveLength(1);
      expect(queue[0].clientMutationId).toBe('pending-entry');
    });
  });

  describe('getPendingSyncCount', () => {
    it('should return count of pending operations only', async () => {
      const { getPendingSyncCount, getBlockedSyncCount } = await import('./offlineNotes');

      expect(await getPendingSyncCount(TEST_USER_ID)).toBe(0);

      await seedOfflineNote(TEST_USER_ID, 'A');
      await seedOfflineNote(TEST_USER_ID, 'B');

      const db = getOfflineDb(TEST_USER_ID);
      await db.syncQueue.add({
        clientMutationId: 'blocked-count-entry',
        operation: 'update',
        entityType: 'note',
        entityId: 'blocked-note',
        payload: {},
        createdAt: Date.now(),
        retryCount: 5,
        status: 'blocked',
        lastError: 'retry later',
        lastAttemptAt: Date.now(),
        blockedAt: Date.now(),
        updatedAt: Date.now(),
      });

      expect(await getPendingSyncCount(TEST_USER_ID)).toBe(2);
      expect(await getBlockedSyncCount(TEST_USER_ID)).toBe(1);
    });
  });

  describe('retryBlockedSyncEntries', () => {
    it('should reset blocked entries back to pending', async () => {
      const { retryBlockedSyncEntries, getBlockedSyncCount, getPendingSyncCount } = await import('./offlineNotes');
      const db = getOfflineDb(TEST_USER_ID);

      await db.syncQueue.add({
        clientMutationId: 'blocked-retry-entry',
        operation: 'update',
        entityType: 'note',
        entityId: 'note-retry',
        payload: {},
        createdAt: 1,
        retryCount: 5,
        status: 'blocked',
        lastError: 'network timeout',
        lastAttemptAt: 2,
        blockedAt: 2,
        updatedAt: 2,
      });

      const retried = await retryBlockedSyncEntries(TEST_USER_ID);
      const resetEntry = await db.syncQueue.where('clientMutationId').equals('blocked-retry-entry').first();

      expect(retried).toBe(1);
      expect(resetEntry?.status).toBe('pending');
      expect(resetEntry?.retryCount).toBe(0);
      expect(resetEntry?.lastError).toBeNull();
      expect(resetEntry?.blockedAt).toBeNull();
      expect(await getBlockedSyncCount(TEST_USER_ID)).toBe(0);
      expect(await getPendingSyncCount(TEST_USER_ID)).toBe(1);
    });
  });

  describe('hydration', () => {
    it('should skip hydration when queued work exists', async () => {
      const { hydrateFromServer } = await import('./offlineNotes');
      const fromMock = vi.mocked(supabase.from);

      const note = await seedOfflineNote(TEST_USER_ID, 'Local only', '<p>Keep me</p>');

      await hydrateFromServer(TEST_USER_ID);

      const db = getOfflineDb(TEST_USER_ID);
      const preserved = await db.notes.get(note.id);
      expect(preserved?.title).toBe('Local only');
      expect(fromMock).not.toHaveBeenCalled();
    });

    it('should preserve non-synced local rows during merge hydration', async () => {
      const { hydrateFromServer } = await import('./offlineNotes');
      const db = getOfflineDb(TEST_USER_ID);
      const fromMock = vi.mocked(supabase.from);

      await db.notes.put({
        id: 'conflict-note',
        userId: TEST_USER_ID,
        title: 'Keep conflict',
        content: '<p>Local</p>',
        pinned: false,
        deletedAt: null,
        createdAt: Date.now(),
        updatedAt: Date.now(),
        syncStatus: 'conflict',
        lastSyncedAt: null,
        serverUpdatedAt: null,
        localUpdatedAt: Date.now(),
        encryptedPayload: null,
        encryptionIv: null,
        encryptionVersion: null,
        contentHash: null,
      });

      fromMock.mockImplementation((table: string) => {
        if (table === 'notes') {
          return {
            select: vi.fn().mockReturnValue({
              order: vi.fn().mockResolvedValue({
                data: [
                  {
                    id: 'conflict-note',
                    user_id: TEST_USER_ID,
                    title: '',
                    content: '',
                    pinned: true,
                    deleted_at: null,
                    created_at: new Date('2026-03-01T00:00:00Z').toISOString(),
                    updated_at: new Date('2026-03-10T00:00:00Z').toISOString(),
                    encrypted_payload: 'ciphertext-conflict-note',
                    encryption_iv: 'iv-conflict-note',
                    encryption_version: 1,
                    content_hash: 'hash-conflict-note',
                  },
                ],
                error: null,
              }),
            }),
          };
        }

        if (table === 'tags' || table === 'note_tags') {
          return {
            select: vi.fn().mockResolvedValue({ data: [], error: null }),
          };
        }

        throw new Error(`Unexpected hydration table "${table}"`);
      });

      await hydrateFromServer(TEST_USER_ID);

      const preserved = await db.notes.get('conflict-note');
      const meta = await db.meta.get('hydration');

      expect(preserved?.syncStatus).toBe('conflict');
      expect(preserved?.title).toBe('Keep conflict');
      expect(preserved?.content).toBe('<p>Local</p>');
      expect(meta?.status).toBe('complete');
    });

    it('should reset hydration metadata after a failed hydration attempt', async () => {
      const { hydrateFromServer } = await import('./offlineNotes');
      const db = getOfflineDb(TEST_USER_ID);
      const fromMock = vi.mocked(supabase.from);

      fromMock.mockImplementation((table: string) => {
        if (table === 'notes') {
          return {
            select: vi.fn().mockReturnValue({
              order: vi.fn().mockResolvedValue({ data: null, error: new Error('notes down') }),
            }),
          };
        }

        throw new Error(`Unexpected hydration table "${table}"`);
      });

      await expect(hydrateFromServer(TEST_USER_ID)).rejects.toThrow('notes down');

      const meta = await db.meta.get('hydration');
      expect(meta?.status).toBe('never');
    });
  });

  // ──────────────────────────────────────────────────
  // Server → local realtime sync
  // ──────────────────────────────────────────────────

  describe('upsertNoteFromServer', () => {
    it('rejects plaintext notes from server', async () => {
      const { upsertNoteFromServer } = await import('./offlineNotes');

      await expect(
        upsertNoteFromServer(TEST_USER_ID, {
          id: 'plaintext-server-note',
          title: 'Plain',
          content: '<p>Plain</p>',
          createdAt: new Date(),
          updatedAt: new Date(),
          tags: [],
          pinned: false,
          deletedAt: null,
        })
      ).rejects.toThrow('Refusing to persist server note for unsafe plaintext note');
    });

    it('should insert new note from server', async () => {
      const { upsertNoteFromServer } = await import('./offlineNotes');

      const serverNote = {
        id: 'server-note-1',
        title: '',
        content: '',
        createdAt: new Date(),
        updatedAt: new Date(),
        tags: [],
        pinned: false,
        deletedAt: null,
        ...encryptedNoteFields('server-note-1'),
      };

      await upsertNoteFromServer(TEST_USER_ID, serverNote);

      const db = getOfflineDb(TEST_USER_ID);
      const stored = await db.notes.get('server-note-1');

      expect(stored).toBeDefined();
      expect(stored!.title).toBe('');
      expect(stored!.encryptedPayload).toBe('ciphertext-server-note-1');
      expect(stored!.syncStatus).toBe('synced');
    });

    it('should update existing synced note from server', async () => {
      const { upsertNoteFromServer } = await import('./offlineNotes');

      const local = await seedOfflineNote(TEST_USER_ID, 'Local', '<p>L</p>');

      // Mark as synced
      const db = getOfflineDb(TEST_USER_ID);
      await db.notes.update(local.id, { syncStatus: 'synced' });

      const serverNote = {
        id: local.id,
        title: '',
        content: '',
        createdAt: local.createdAt,
        updatedAt: new Date(Date.now() + 10000), // newer
        tags: [],
        pinned: true,
        deletedAt: null,
        ...encryptedNoteFields('updated-server'),
      };

      await upsertNoteFromServer(TEST_USER_ID, serverNote);

      const stored = await db.notes.get(local.id);
      expect(stored!.title).toBe('');
      expect(stored!.encryptedPayload).toBe('ciphertext-updated-server');
      expect(stored!.pinned).toBe(true);
    });

    it('should preserve pending syncStatus when server version is newer', async () => {
      const { upsertNoteFromServer } = await import('./offlineNotes');

      const local = await seedOfflineNote(TEST_USER_ID, 'My Edit', '<p>Edited</p>');

      const serverNote = {
        id: local.id,
        title: '',
        content: '',
        createdAt: local.createdAt,
        updatedAt: new Date(Date.now() + 10000),
        tags: [],
        pinned: false,
        deletedAt: null,
        ...encryptedNoteFields('pending-server'),
      };

      await upsertNoteFromServer(TEST_USER_ID, serverNote);

      const db = getOfflineDb(TEST_USER_ID);
      const stored = await db.notes.get(local.id);

      // Server data is written (title/content updated) because server timestamp
      // is newer than local. But syncStatus stays 'pending' so the sync queue
      // will still push the local version when processQueue runs next.
      expect(stored!.syncStatus).toBe('pending');
      expect(stored!.title).toBe('');
      expect(stored!.content).toBe('');
      expect(stored!.encryptedPayload).toBe('ciphertext-pending-server');
    });

    // The realtime handler shows a server row only when this applied it. An older
    // echo of the writer's own save, arriving over newer unsynced words, must report
    // that it was not applied, or the screen reverts while IndexedDB keeps the words.
    it('reports whether it applied the server row', async () => {
      const { upsertNoteFromServer } = await import('./offlineNotes');
      const local = await seedOfflineNote(TEST_USER_ID, 'Newer', '<p>photo to </p>');
      const db = getOfflineDb(TEST_USER_ID);
      const localUpdatedAt = (await db.notes.get(local.id))!.localUpdatedAt!;
      const row = (updatedAt: number, tag: string) => ({
        id: local.id, title: '', content: '', createdAt: local.createdAt,
        updatedAt: new Date(updatedAt), tags: [], pinned: false, deletedAt: null,
        ...encryptedNoteFields(tag),
      });

      expect(await upsertNoteFromServer(TEST_USER_ID, row(localUpdatedAt - 1000, 'older-echo'))).toBe(false);
      expect((await db.notes.get(local.id))!.encryptedPayload).not.toBe('ciphertext-older-echo');

      expect(await upsertNoteFromServer(TEST_USER_ID, row(localUpdatedAt + 1000, 'newer'))).toBe(true);
      expect(await upsertNoteFromServer(TEST_USER_ID, { ...row(Date.now(), 'brand-new'), id: 'brand-new' })).toBe(true);
    });

    it('should not create sync queue entries (server → local path)', async () => {
      const { upsertNoteFromServer } = await import('./offlineNotes');

      const serverNote = {
        id: 'no-queue-note',
        title: '',
        content: '',
        createdAt: new Date(),
        updatedAt: new Date(),
        tags: [],
        pinned: false,
        deletedAt: null,
        ...encryptedNoteFields('no-queue-note'),
      };

      await upsertNoteFromServer(TEST_USER_ID, serverNote);

      const db = getOfflineDb(TEST_USER_ID);
      const queue = await db.syncQueue.toArray();

      expect(queue).toHaveLength(0);
    });
  });

  describe('recordRefusedSoftDelete', () => {
    // A soft delete from another device arrives as an update. Over newer unsynced
    // words upsertNoteFromServer refuses it, so the note must stay, as a conflict.
    async function seedEditedNote() {
      const local = await seedOfflineNote(TEST_USER_ID, 'Edited', '<p>new words</p>');
      const db = getOfflineDb(TEST_USER_ID);
      await db.notes.update(local.id, encryptedNoteFields('local-words'));
      const stored = (await db.notes.get(local.id))!;
      const fadedRow = {
        id: local.id, title: '', content: '', createdAt: local.createdAt,
        updatedAt: new Date(stored.localUpdatedAt! - 1000), tags: [], pinned: false,
        deletedAt: new Date(stored.localUpdatedAt! - 1000),
        ...encryptedNoteFields('server-old'),
      };
      return { local, db, fadedRow };
    }

    it('marks a refused soft delete over unsynced edits as a conflict and keeps the words', async () => {
      const { upsertNoteFromServer, recordRefusedSoftDelete } = await import('./offlineNotes');
      const { local, db, fadedRow } = await seedEditedNote();

      expect(await upsertNoteFromServer(TEST_USER_ID, fadedRow)).toBe(false);
      const result = await recordRefusedSoftDelete(TEST_USER_ID, local.id);

      expect(result.conflict).toBe(true);
      if (result.conflict) {
        expect(result.localNote.syncStatus).toBe('conflict');
        expect(result.localNote.encryptedPayload).toBe('ciphertext-local-words');
      }
      const stored = await db.notes.get(local.id);
      expect(stored!.syncStatus).toBe('conflict');
      expect(stored!.deletedAt).toBeNull();
      expect(stored!.encryptedPayload).toBe('ciphertext-local-words');
    });

    it('is not a conflict when this device restored the note and the restore is queued', async () => {
      const { softDeleteNoteOffline, restoreNoteOffline, recordRefusedSoftDelete } = await import('./offlineNotes');
      const { local, db } = await seedEditedNote();
      await softDeleteNoteOffline(TEST_USER_ID, local.id);
      await restoreNoteOffline(TEST_USER_ID, local.id);

      expect(await recordRefusedSoftDelete(TEST_USER_ID, local.id)).toEqual({ conflict: false });
      expect((await db.notes.get(local.id))!.syncStatus).toBe('pending');
    });

    it('is not a conflict when this device already faded the note', async () => {
      const { softDeleteNoteOffline, recordRefusedSoftDelete } = await import('./offlineNotes');
      const { local, db } = await seedEditedNote();
      await softDeleteNoteOffline(TEST_USER_ID, local.id);
      await db.syncQueue.clear();

      expect(await recordRefusedSoftDelete(TEST_USER_ID, local.id)).toEqual({ conflict: false });
      expect((await db.notes.get(local.id))!.syncStatus).toBe('pending');
    });

    it('is not a conflict for a note IndexedDB does not hold', async () => {
      const { recordRefusedSoftDelete } = await import('./offlineNotes');
      expect(await recordRefusedSoftDelete(TEST_USER_ID, 'missing')).toEqual({ conflict: false });
    });

    it('lets a soft delete over a synced note apply, so there is nothing to record', async () => {
      const { upsertNoteFromServer } = await import('./offlineNotes');
      const { local, db, fadedRow } = await seedEditedNote();
      await db.notes.update(local.id, { syncStatus: 'synced' });

      expect(await upsertNoteFromServer(TEST_USER_ID, fadedRow)).toBe(true);
      expect((await db.notes.get(local.id))!.deletedAt).toBe(fadedRow.deletedAt.getTime());
    });
  });

  describe('deleteNoteFromServer', () => {
    it('should remove note and tag associations from IndexedDB when local state is clean', async () => {
      const { deleteNoteFromServer } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'To Remove', '<p>R</p>');

      const db = getOfflineDb(TEST_USER_ID);
      await db.noteTags.add({ noteId: note.id, tagId: 'some-tag', syncStatus: 'synced', lastSyncedAt: Date.now() });

      // Clear the sync queue from the create operation
      await db.syncQueue.clear();
      await db.notes.update(note.id, { syncStatus: 'synced' });

      const result = await deleteNoteFromServer(TEST_USER_ID, note.id);

      expect(result).toEqual({ deleted: true });
      const stored = await db.notes.get(note.id);
      expect(stored).toBeUndefined();

      const associations = await db.noteTags.where('noteId').equals(note.id).toArray();
      expect(associations).toHaveLength(0);

      // Should NOT have created any sync queue entries
      const queue = await db.syncQueue.toArray();
      expect(queue).toHaveLength(0);
    });

    it('should preserve notes with unsynced work and mark them as conflicts', async () => {
      const { deleteNoteFromServer } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'Pending Note', '<p>Keep me</p>');

      const db = getOfflineDb(TEST_USER_ID);
      await db.noteTags.add({
        noteId: note.id,
        tagId: 'some-tag',
        syncStatus: 'synced',
        lastSyncedAt: Date.now(),
      });

      const result = await deleteNoteFromServer(TEST_USER_ID, note.id);

      expect(result.deleted).toBe(false);
      if (result.deleted) {
        return;
      }

      const stored = await db.notes.get(note.id);
      expect(stored?.syncStatus).toBe('conflict');

      const associations = await db.noteTags.where('noteId').equals(note.id).toArray();
      expect(associations).toHaveLength(1);
      expect(result.localNote.id).toBe(note.id);
    });

    it('should throw when conflict state cannot be persisted locally', async () => {
      const { deleteNoteFromServer } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'Pending Note', '<p>Keep me</p>');
      const db = getOfflineDb(TEST_USER_ID);
      const updateSpy = vi
        .spyOn(db.notes, 'update')
        .mockRejectedValueOnce(new Error('quota exceeded'));

      await expect(deleteNoteFromServer(TEST_USER_ID, note.id)).rejects.toThrow('quota exceeded');

      const stored = await db.notes.get(note.id);
      expect(stored?.syncStatus).toBe('pending');

      updateSpy.mockRestore();
    });
  });

  // ──────────────────────────────────────────────────
  // Batch operations
  // ──────────────────────────────────────────────────

  // ──────────────────────────────────────────────────
  // markNoteSynced
  // ──────────────────────────────────────────────────

  describe('markNoteSynced', () => {
    it('should update sync status and server timestamp', async () => {
      const { markNoteSynced } = await import('./offlineNotes');

      const note = await seedOfflineNote(TEST_USER_ID, 'Sync Me', '<p>S</p>');
      const serverTime = new Date('2026-01-15T12:00:00Z');

      await markNoteSynced(TEST_USER_ID, note.id, serverTime);

      const db = getOfflineDb(TEST_USER_ID);
      const stored = await db.notes.get(note.id);

      expect(stored!.syncStatus).toBe('synced');
      expect(stored!.lastSyncedAt).toBe(serverTime.getTime());
      expect(stored!.serverUpdatedAt).toBe(serverTime.getTime());
    });
  });

  describe('sync queue reporting', () => {
    async function queueEntry(overrides: Record<string, unknown>) {
      const db = getOfflineDb(TEST_USER_ID);
      await db.syncQueue.add({
        clientMutationId: `mut-${Math.random().toString(36).slice(2, 10)}`,
        operation: 'update',
        entityType: 'note',
        entityId: 'note-x',
        payload: {},
        createdAt: Date.now(),
        retryCount: 0,
        status: 'pending',
        lastError: null,
        lastAttemptAt: null,
        blockedAt: null,
        updatedAt: Date.now(),
        ...overrides,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      } as any);
    }

    beforeEach(async () => {
      await getOfflineDb(TEST_USER_ID).syncQueue.clear();
    });

    it('counts pending and blocked entries separately', async () => {
      await queueEntry({ status: 'pending' });
      await queueEntry({ status: 'pending' });
      await queueEntry({ status: 'blocked', blockedAt: 1, lastError: '[42501] denied' });

      const snapshot = await getSyncQueueSnapshot(TEST_USER_ID);

      expect(snapshot.pendingCount).toBe(2);
      expect(snapshot.blockedCount).toBe(1);
      expect(snapshot.blockedReason).toBe('[42501] denied');
    });

    it('reports the most recently blocked entry as the reason', async () => {
      await queueEntry({ status: 'blocked', blockedAt: 100, lastError: 'older failure' });
      await queueEntry({ status: 'blocked', blockedAt: 900, lastError: 'newest failure' });
      await queueEntry({ status: 'blocked', blockedAt: 500, lastError: 'middle failure' });

      const snapshot = await getSyncQueueSnapshot(TEST_USER_ID);

      expect(snapshot.blockedCount).toBe(3);
      expect(snapshot.blockedReason).toBe('newest failure');
      await expect(getBlockedSyncReason(TEST_USER_ID)).resolves.toBe('newest failure');
    });

    it('clears queued note creates regardless of their state', async () => {
      await queueEntry({ operation: 'create', entityId: 'note-a', status: 'blocked', blockedAt: 1 });
      await queueEntry({ operation: 'create', entityId: 'note-a', status: 'pending' });
      await queueEntry({ operation: 'update', entityId: 'note-a', status: 'pending' });
      await queueEntry({ operation: 'create', entityId: 'note-b', status: 'blocked', blockedAt: 1 });

      const cleared = await clearQueuedNoteCreates(TEST_USER_ID, 'note-a');

      expect(cleared).toBe(2);
      const remaining = await getOfflineDb(TEST_USER_ID).syncQueue.toArray();
      // The update for the same note and the other note's create both survive.
      expect(remaining.map((e) => `${e.entityId}:${e.operation}`).sort()).toEqual([
        'note-a:update',
        'note-b:create',
      ]);
    });

    it('reports no reason when nothing is blocked', async () => {
      await queueEntry({ status: 'pending' });

      const snapshot = await getSyncQueueSnapshot(TEST_USER_ID);

      expect(snapshot.blockedCount).toBe(0);
      expect(snapshot.blockedReason).toBeNull();
      await expect(getBlockedSyncReason(TEST_USER_ID)).resolves.toBeNull();
    });
  });
});
