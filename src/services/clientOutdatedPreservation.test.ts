/**
 * Offline data preservation and per-account isolation when an automatic session
 * timeout closes the database without deleting unsent encrypted work (P2).
 */
import 'fake-indexeddb/auto';
import { afterEach, describe, expect, it } from 'vitest';
import { clearOfflineDb, closeOfflineDb, getOfflineDb } from '../lib/offlineDb';
import { hasUnsentOfflineWork, queueSyncOperation } from './offlineNotes';

const USER_A = 'preserve-user-a';
const USER_B = 'preserve-user-b';

afterEach(async () => {
  for (const userId of [USER_A, USER_B]) {
    getOfflineDb(userId);
    await clearOfflineDb();
  }
});

describe('closeOfflineDb preservation and account isolation', () => {
  it('preserves unsent queue entries for the same account while isolating other accounts', async () => {
    expect(await hasUnsentOfflineWork(USER_A)).toBe(false);

    await queueSyncOperation(USER_A, 'update', 'note', 'note-1', {
      encrypted_payload: 'cipher-a',
      encryption_iv: 'iv-a',
      encryption_version: 1,
      content_hash: 'hash-a',
    });
    expect(await hasUnsentOfflineWork(USER_A)).toBe(true);

    // Automatic session timeout closes without deleting.
    closeOfflineDb();

    // Another account signing in opens its own database and sees zero rows from User A.
    const dbB = getOfflineDb(USER_B);
    expect(await dbB.syncQueue.toArray()).toEqual([]);
    expect(await hasUnsentOfflineWork(USER_B)).toBe(false);

    // User A signing back in (even after restart/upgrade) recovers all unsent work.
    closeOfflineDb();
    const dbA = getOfflineDb(USER_A);
    const recovered = await dbA.syncQueue.toArray();
    expect(recovered).toHaveLength(1);
    expect(recovered[0].entityId).toBe('note-1');
    expect(await hasUnsentOfflineWork(USER_A)).toBe(true);
  });

  it('treats unresolved conflicts as unsent work', async () => {
    const dbA = getOfflineDb(USER_A);
    await dbA.conflicts.put({
      noteId: 'note-conflict',
      localUpdatedAt: Date.now(),
      serverNote: {
        id: 'note-conflict',
        encrypted_payload: 'cipher',
        encryption_iv: 'iv',
        encryption_version: 1,
        content_hash: 'hash',
        pinned: false,
        deleted_at: null,
        created_at: new Date().toISOString(),
        updated_at: new Date().toISOString(),
      },
      detectedAt: Date.now(),
    });

    expect(await hasUnsentOfflineWork(USER_A)).toBe(true);
  });

  it('bounds a stalled IndexedDB probe and conservatively returns true', async () => {
    const dbA = getOfflineDb(USER_A);
    const original = dbA.syncQueue.count.bind(dbA.syncQueue);
    dbA.syncQueue.count = (() => new Promise<number>(() => {})) as typeof dbA.syncQueue.count;
    try {
      await expect(hasUnsentOfflineWork(USER_A, 20)).resolves.toBe(true);
    } finally {
      dbA.syncQueue.count = original;
    }
  });
});
