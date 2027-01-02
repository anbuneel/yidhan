/**
 * syncEngine — pullRemoteChanges and fullSync.
 *
 * Split from the former 2,386-line syncEngine.test.ts. Module mocks live in
 * src/test/syncEngineMocks.ts; builders and the reset helper in
 * src/test/syncEngineTestKit.ts.
 */
import 'fake-indexeddb/auto';
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';

vi.mock('../lib/supabase', async () => (await import('../test/syncEngineMocks')).supabaseMock);
vi.mock('./offlineNotes', async () => (await import('../test/syncEngineMocks')).offlineNotesMock);
vi.mock('./offlineTags', async () => (await import('../test/syncEngineMocks')).offlineTagsMock);
vi.mock('../lib/encryption', async () => (await import('../test/syncEngineMocks')).encryptionMock);
vi.mock('./encryptedNotes', async () => (await import('../test/syncEngineMocks')).encryptedNotesMock);
vi.mock('./noteTagSync', async () => (await import('../test/syncEngineMocks')).noteTagSyncMock);
vi.mock('./schemaVersion', async () => (await import('../test/syncEngineMocks')).schemaVersionMock);

import { clearSyncState, invalidateSyncPullCursors, isSyncInProgress, processQueue, pullRemoteChanges, fullSync, resumeSync } from './syncEngine';
import { getOfflineDb } from '../lib/offlineDb';
import type { SyncQueueEntry } from '../lib/offlineDb';
import { mockFrom, mockFetchAllPaginated, mockGetPendingSyncQueue } from '../test/syncEngineMocks';
import { TEST_USER_ID, resetSyncTestState, clearTestDb, buildEntry, buildServerNoteRow, buildSyncedLocalNote, createDeferred, encryptedServerFields } from '../test/syncEngineTestKit';

describe('pullRemoteChanges behavior', () => {
  beforeEach(async () => {
    resetSyncTestState();
    await clearTestDb('notes', 'tags', 'noteTags', 'syncQueue');
  });

  afterEach(async () => {
    clearSyncState();
    resumeSync();
    await clearTestDb('notes', 'tags', 'noteTags', 'syncQueue');
  });

  it('should apply pulled notes to IndexedDB', async () => {
    const serverNote = {
      id: 'pulled-note-1',
      title: '',
      content: '',
      pinned: false,
      deleted_at: null,
      created_at: '2026-01-10T00:00:00Z',
      updated_at: '2026-01-15T00:00:00Z',
      ...encryptedServerFields('pulled-note-1'),
    };

    // Notes data pull
    mockFetchAllPaginated
      .mockResolvedValueOnce({ data: [serverNote], error: null }) // notes pull
      .mockResolvedValueOnce({ data: [{ id: 'pulled-note-1' }], error: null }) // notes membership
      .mockResolvedValueOnce({ data: [], error: null }) // tags pull
      .mockResolvedValueOnce({ data: [], error: null }); // tags membership

    const result = await pullRemoteChanges(TEST_USER_ID);

    expect(result.pulledNotes).toBe(1);
    expect(result.errors).toHaveLength(0);

    const db = getOfflineDb(TEST_USER_ID);
    const stored = await db.notes.get('pulled-note-1');
    expect(stored).toBeDefined();
    expect(stored!.title).toBe('');
    expect(stored!.encryptedPayload).toBe('ciphertext-pulled-note-1');
    expect(stored!.syncStatus).toBe('synced');
    // Simulate a fresh session opening an older store from before hash acknowledgements shipped.
    await db.notes.update(serverNote.id, { confirmedContentHash: undefined });
    clearSyncState();
    const gt = vi.fn().mockReturnThis();
    const query = { select: () => query, gt };
    mockFrom.mockReturnValue(query);
    for (const requiresConfirmation of [true, false]) {
      gt.mockClear();
      mockFetchAllPaginated
        .mockImplementationOnce(async factory => {
          factory();
          if (requiresConfirmation) expect(gt).not.toHaveBeenCalled();
          else expect(gt).toHaveBeenCalledWith('updated_at', serverNote.updated_at.replace('Z', '.000Z'));
          return { data: [serverNote], error: null };
        })
        .mockResolvedValueOnce({ data: [{ id: serverNote.id }], error: null })
        .mockResolvedValueOnce({ data: [], error: null })
        .mockResolvedValueOnce({ data: [], error: null });
      await pullRemoteChanges(TEST_USER_ID);
      expect((await db.notes.get(serverNote.id))?.confirmedContentHash).toBe(serverNote.content_hash);
    }
  });

  it('caches the legacy confirmation check once clean, skips db.notes.toArray(), and re-checks after clearSyncState()', async () => {
    const db = getOfflineDb(TEST_USER_ID);
    const serverNote = {
      id: 'cached-note-1',
      title: '',
      content: '',
      pinned: false,
      deleted_at: null,
      created_at: '2026-11-01T00:00:00Z',
      updated_at: '2026-11-02T00:00:00Z',
      ...encryptedServerFields('cached-note-1'),
    };
    await db.notes.put(buildSyncedLocalNote('cached-note-1', {
      syncStatus: 'synced',
      confirmedContentHash: undefined,
    }));

    const gt = vi.fn().mockReturnThis();
    const query = { select: () => query, gt };
    mockFrom.mockReturnValue(query);

    const mockCleanPull = (expectFull: boolean) => {
      gt.mockClear();
      mockFetchAllPaginated
        .mockImplementationOnce(async factory => {
          factory();
          if (expectFull) expect(gt).not.toHaveBeenCalled();
          else expect(gt).toHaveBeenCalledWith('updated_at', serverNote.updated_at.replace('Z', '.000Z'));
          return { data: [serverNote], error: null };
        })
        .mockResolvedValueOnce({ data: [{ id: serverNote.id }], error: null })
        .mockResolvedValueOnce({ data: [], error: null })
        .mockResolvedValueOnce({ data: [], error: null });
    };

    // First pull sees the legacy note, forces since = 0, and marks the user clean.
    mockCleanPull(true);
    await pullRemoteChanges(TEST_USER_ID);
    expect((await db.notes.get(serverNote.id))?.confirmedContentHash).toBe(serverNote.content_hash);

    // Steady-state pull must not call db.notes.toArray() or re-scan synced payloads.
    const toArraySpy = vi.spyOn(db.notes, 'toArray');
    const syncedToArrayCalls: string[] = [];
    const origWhere = db.notes.where.bind(db.notes);
    const whereSpy = vi.spyOn(db.notes, 'where').mockImplementation(((indexOrCrit: string) => {
      const clause = origWhere(indexOrCrit);
      const origEquals = clause.equals.bind(clause);
      clause.equals = ((value: unknown) => {
        const col = origEquals(value as string);
        if (indexOrCrit === 'syncStatus' && value === 'synced') {
          const origColToArray = col.toArray.bind(col);
          col.toArray = ((...args: Parameters<typeof col.toArray>) => {
            syncedToArrayCalls.push('synced.toArray');
            return origColToArray(...args);
          }) as typeof col.toArray;
        }
        return col;
      }) as typeof clause.equals;
      return clause;
    }) as typeof db.notes.where);
    try {
      mockCleanPull(false);
      await pullRemoteChanges(TEST_USER_ID);
      expect(toArraySpy).not.toHaveBeenCalled();
      expect(syncedToArrayCalls).toEqual([]);
    } finally {
      toArraySpy.mockRestore();
      whereSpy.mockRestore();
    }

    // After clearSyncState(), a legacy note in the store triggers a full pull again.
    await db.notes.update(serverNote.id, { confirmedContentHash: undefined });
    clearSyncState();
    mockCleanPull(true);
    await pullRemoteChanges(TEST_USER_ID);
    expect((await db.notes.get(serverNote.id))?.confirmedContentHash).toBe(serverNote.content_hash);

    // After invalidateSyncPullCursors(), the check also resets for that user.
    await db.notes.update(serverNote.id, { confirmedContentHash: undefined });
    await invalidateSyncPullCursors(TEST_USER_ID);
    mockCleanPull(true);
    await pullRemoteChanges(TEST_USER_ID);
    expect((await db.notes.get(serverNote.id))?.confirmedContentHash).toBe(serverNote.content_hash);
  });

  it('does not cache clean state when the confirmation full pull fails or clearSyncState() runs mid-pull', async () => {
    const db = getOfflineDb(TEST_USER_ID);
    const serverNote = {
      id: 'retry-confirm-note',
      title: '',
      content: '',
      pinned: false,
      deleted_at: null,
      created_at: '2026-11-01T00:00:00Z',
      updated_at: '2026-11-02T00:00:00Z',
      ...encryptedServerFields('retry-confirm-note'),
    };
    await db.notes.put(buildSyncedLocalNote('retry-confirm-note', {
      syncStatus: 'synced',
      confirmedContentHash: undefined,
    }));

    const gt = vi.fn().mockReturnThis();
    const query = { select: () => query, gt };
    mockFrom.mockReturnValue(query);

    // 1. Failed confirmation pull leaves the user uncached; next pull still forces since = 0.
    mockFetchAllPaginated
      .mockImplementationOnce(async factory => {
        factory();
        expect(gt).not.toHaveBeenCalled();
        return { data: [], error: new Error('network down') };
      })
      .mockResolvedValueOnce({ data: [{ id: serverNote.id }], error: null })
      .mockResolvedValueOnce({ data: [], error: null })
      .mockResolvedValueOnce({ data: [], error: null });
    await pullRemoteChanges(TEST_USER_ID);
    expect((await db.notes.get(serverNote.id))?.confirmedContentHash).toBeUndefined();

    // 2. If clearSyncState() runs while the confirmation pull is in flight, completing
    //    that pull must not mark the user clean for the next session.
    const gate = createDeferred<{ data: typeof serverNote[]; error: null }>();
    gt.mockClear();
    mockFetchAllPaginated
      .mockImplementationOnce(async factory => {
        factory();
        expect(gt).not.toHaveBeenCalled();
        return gate.promise;
      })
      .mockResolvedValueOnce({ data: [{ id: serverNote.id }], error: null })
      .mockResolvedValueOnce({ data: [], error: null })
      .mockResolvedValueOnce({ data: [], error: null });

    const inFlight = pullRemoteChanges(TEST_USER_ID);
    await vi.waitFor(() => expect(mockFetchAllPaginated).toHaveBeenCalledTimes(5));
    clearSyncState();
    gate.resolve({ data: [serverNote], error: null });
    await inFlight;

    // Seed a legacy row without calling clearSyncState() again: because the in-flight
    // pull saw an older epoch, the cache stayed empty and this pull still forces since = 0.
    await db.notes.update(serverNote.id, { confirmedContentHash: undefined });
    gt.mockClear();
    mockFetchAllPaginated
      .mockImplementationOnce(async factory => {
        factory();
        expect(gt).not.toHaveBeenCalled();
        return { data: [serverNote], error: null };
      })
      .mockResolvedValueOnce({ data: [{ id: serverNote.id }], error: null })
      .mockResolvedValueOnce({ data: [], error: null })
      .mockResolvedValueOnce({ data: [], error: null });
    await pullRemoteChanges(TEST_USER_ID);
    expect((await db.notes.get(serverNote.id))?.confirmedContentHash).toBe(serverNote.content_hash);
  });

  it('reconciles deletions and missing rows using primaryKeys() without db.notes.toArray()', async () => {
    const db = getOfflineDb(TEST_USER_ID);
    const kept = buildSyncedLocalNote('kept-note', { syncStatus: 'synced', confirmedContentHash: 'hash-kept-note' });
    const deleted = buildSyncedLocalNote('deleted-note', { syncStatus: 'synced', confirmedContentHash: 'hash-deleted-note' });
    const pending = buildSyncedLocalNote('pending-note', { syncStatus: 'pending', confirmedContentHash: null });
    await db.notes.bulkPut([kept, deleted, pending]);

    // Warm the confirmation cache on an initial clean pull.
    mockFetchAllPaginated
      .mockResolvedValueOnce({ data: [], error: null })
      .mockResolvedValueOnce({ data: [{ id: 'kept-note' }, { id: 'deleted-note' }], error: null })
      .mockResolvedValueOnce({ data: [], error: null })
      .mockResolvedValueOnce({ data: [], error: null });
    await pullRemoteChanges(TEST_USER_ID);

    const serverMissingNote = buildServerNoteRow('brand-new-server-note');
    const toArraySpy = vi.spyOn(db.notes, 'toArray');
    try {
      // Server dropped 'deleted-note' and gained 'brand-new-server-note'.
      mockFetchAllPaginated
        .mockResolvedValueOnce({ data: [], error: null }) // incremental pull
        .mockResolvedValueOnce({ data: [{ id: 'kept-note' }, { id: 'brand-new-server-note' }], error: null }) // membership
        .mockResolvedValueOnce({ data: [serverMissingNote], error: null }) // lacksServerRows full pull
        .mockResolvedValueOnce({ data: [], error: null }) // tags pull
        .mockResolvedValueOnce({ data: [], error: null }); // tags membership

      const result = await pullRemoteChanges(TEST_USER_ID);
      expect(toArraySpy).not.toHaveBeenCalled();
      expect(result.deletedNotes).toBe(1);
      expect(result.pulledNotes).toBe(1);
      expect(await db.notes.get('deleted-note')).toBeUndefined();
      expect(await db.notes.get('kept-note')).toBeDefined();
      expect(await db.notes.get('pending-note')).toBeDefined();
      expect(await db.notes.get('brand-new-server-note')).toBeDefined();
    } finally {
      toArraySpy.mockRestore();
    }
  });

  it('should reject plaintext notes pulled from the server', async () => {
    const serverNote = {
      id: 'plaintext-pulled-note',
      title: 'Plaintext',
      content: '<p>Server content</p>',
      pinned: false,
      deleted_at: null,
      created_at: '2026-01-10T00:00:00Z',
      updated_at: '2026-01-15T00:00:00Z',
      encrypted_payload: null,
      encryption_iv: null,
      encryption_version: null,
      content_hash: null,
    };

    mockFetchAllPaginated
      .mockResolvedValueOnce({ data: [serverNote], error: null })
      .mockResolvedValueOnce({ data: [{ id: 'plaintext-pulled-note' }], error: null })
      .mockResolvedValueOnce({ data: [], error: null })
      .mockResolvedValueOnce({ data: [], error: null });

    const result = await pullRemoteChanges(TEST_USER_ID);

    expect(result.pulledNotes).toBe(0);
    expect(result.errors[0]?.error.message).toContain('Refusing to store plaintext server note');

    const db = getOfflineDb(TEST_USER_ID);
    await expect(db.notes.get('plaintext-pulled-note')).resolves.toBeUndefined();
  });

  it('should keep display chronology separate from the sync cursor when pulling notes', async () => {
    const serverNote = {
      id: 'pulled-imported-note',
      title: '',
      content: '',
      pinned: false,
      deleted_at: null,
      created_at: '2024-01-10T00:00:00Z',
      display_updated_at: '2024-01-12T00:00:00Z',
      updated_at: '2026-03-12T00:00:00Z',
      ...encryptedServerFields('pulled-imported-note'),
    };

    mockFetchAllPaginated
      .mockResolvedValueOnce({ data: [serverNote], error: null })
      .mockResolvedValueOnce({ data: [{ id: 'pulled-imported-note' }], error: null })
      .mockResolvedValueOnce({ data: [], error: null })
      .mockResolvedValueOnce({ data: [], error: null });

    await pullRemoteChanges(TEST_USER_ID);

    const db = getOfflineDb(TEST_USER_ID);
    const stored = await db.notes.get('pulled-imported-note');
    expect(stored?.updatedAt).toBe(new Date('2024-01-12T00:00:00Z').getTime());
    expect(stored?.serverUpdatedAt).toBe(new Date('2026-03-12T00:00:00Z').getTime());
    expect(stored?.lastSyncedAt).toBe(new Date('2026-03-12T00:00:00Z').getTime());
  });

  it('should skip notes with pending syncStatus', async () => {
    const db = getOfflineDb(TEST_USER_ID);

    // Seed a local note with pending changes
    await db.notes.put({
      id: 'pending-note',
      userId: TEST_USER_ID,
      title: '',
      content: '',
      pinned: false,
      deletedAt: null,
      createdAt: Date.now(),
      updatedAt: Date.now(),
      syncStatus: 'pending', // <-- pending
      lastSyncedAt: null,
      serverUpdatedAt: null,
      localUpdatedAt: Date.now(),
      encryptedPayload: 'ciphertext-pending-note',
      encryptionIv: 'iv-pending-note',
      encryptionVersion: 1,
      contentHash: 'hash-pending-note',
    });

    const serverNote = {
      id: 'pending-note',
      title: '',
      content: '',
      pinned: false,
      deleted_at: null,
      created_at: '2026-01-10T00:00:00Z',
      updated_at: '2026-01-15T00:00:00Z',
      ...encryptedServerFields('pending-note'),
    };

    mockFetchAllPaginated
      .mockResolvedValueOnce({ data: [serverNote], error: null }) // notes pull
      .mockResolvedValueOnce({ data: [{ id: 'pending-note' }], error: null }) // notes membership
      .mockResolvedValueOnce({ data: [], error: null }) // tags pull
      .mockResolvedValueOnce({ data: [], error: null }); // tags membership

    const result = await pullRemoteChanges(TEST_USER_ID);

    // Note should be skipped (not counted as pulled)
    expect(result.pulledNotes).toBe(0);

    // Local version should be preserved
    const stored = await db.notes.get('pending-note');
    expect(stored!.encryptedPayload).toBe('ciphertext-pending-note');
    expect(stored!.syncStatus).toBe('pending');
  });

  it('should delete synced-only notes missing from server membership', async () => {
    const db = getOfflineDb(TEST_USER_ID);

    // Seed a synced note that no longer exists on server
    await db.notes.put({
      id: 'deleted-on-server',
      userId: TEST_USER_ID,
      title: '',
      content: '',
      pinned: false,
      deletedAt: null,
      createdAt: Date.now(),
      updatedAt: Date.now(),
      syncStatus: 'synced',
      lastSyncedAt: Date.now(),
      serverUpdatedAt: Date.now(),
      localUpdatedAt: Date.now(),
      encryptedPayload: 'ciphertext-deleted-on-server',
      encryptionIv: 'iv-deleted-on-server',
      encryptionVersion: 1,
      contentHash: 'hash-deleted-on-server',
    });

    mockFetchAllPaginated
      .mockResolvedValueOnce({ data: [], error: null }) // notes pull (no updates)
      .mockResolvedValueOnce({ data: [], error: null }) // notes membership (empty = note was deleted)
      .mockResolvedValueOnce({ data: [], error: null }) // tags pull
      .mockResolvedValueOnce({ data: [], error: null }); // tags membership

    const result = await pullRemoteChanges(TEST_USER_ID);

    expect(result.deletedNotes).toBe(1);

    // Note should be removed from IndexedDB
    const stored = await db.notes.get('deleted-on-server');
    expect(stored).toBeUndefined();
  });

  it('should return errors when notes pull fails but still process tags', async () => {
    const serverTag = {
      id: 'tag-1',
      name: 'Work',
      color: 'terracotta',
      created_at: '2026-01-10T00:00:00Z',
    };

    mockFetchAllPaginated
      .mockResolvedValueOnce({ data: [], error: new Error('notes fetch failed') }) // notes pull ERROR
      .mockResolvedValueOnce({ data: [], error: null }) // notes membership
      .mockResolvedValueOnce({ data: [serverTag], error: null }) // tags pull (succeeds)
      .mockResolvedValueOnce({ data: [{ id: 'tag-1' }], error: null }); // tags membership

    const result = await pullRemoteChanges(TEST_USER_ID);

    // Notes error should be recorded
    expect(result.errors.length).toBeGreaterThanOrEqual(1);
    expect(result.errors[0].entity).toBe('notes');
    expect(result.errors[0].operation).toBe('data');

    // Tags should still be pulled successfully
    expect(result.pulledTags).toBe(1);
    const db = getOfflineDb(TEST_USER_ID);
    const storedTag = await db.tags.get('tag-1');
    expect(storedTag).toBeDefined();
    expect(storedTag!.name).toBe('Work');
  });
});

describe('the pull mark', () => {
  const T0 = '2026-01-15T00:00:00.000Z';
  const T1 = '2026-01-16T00:00:00.000Z';
  const T2 = '2026-01-17T00:00:00.000Z';
  const db = getOfflineDb(TEST_USER_ID);
  const tag = (id: string, updated_at: string) => ({ id, name: id, color: 'gold', created_at: T0, updated_at });
  type Page = { data: unknown[]; error: Error | null };

  /** One pull over these replies. Returns the time each table was asked for newer rows than. */
  async function pull(replies: { notes?: Page; tags?: Page }, during?: () => Promise<unknown>) {
    const since: Record<string, string | null> = {};
    let table = '';
    const query = { select: () => query, gt: (_column: string, time: string) => { since[table] = time; return query; } };
    mockFrom.mockImplementation((name: string) => { table = name; return query; });
    const ids = async (name: 'notes' | 'tags') => ({
      data: [...(await db[name].toArray()), ...((replies[name]?.data ?? []) as { id: string }[])].map(({ id }) => ({ id })),
      error: null,
    });
    const data = (name: 'notes' | 'tags') => async (factory: () => unknown) => {
      since[name] = null;
      factory();
      if (name === 'tags') await during?.();
      return replies[name] ?? { data: [], error: null };
    };
    mockFetchAllPaginated.mockReset()
      .mockImplementationOnce(data('notes')).mockImplementationOnce(() => ids('notes'))
      .mockImplementationOnce(data('tags')).mockImplementationOnce(() => ids('tags'));
    const result = await pullRemoteChanges(TEST_USER_ID);
    return { since, result };
  }
  const ok = (...data: unknown[]): Page => ({ data, error: null });

  beforeEach(async () => {
    resetSyncTestState();
    await clearTestDb('notes', 'tags', 'noteTags', 'syncQueue');
  });
  afterEach(async () => {
    clearSyncState();
    await clearTestDb('notes', 'tags', 'noteTags', 'syncQueue');
  });

  it('does not move when a pull fails half way, though what it read is kept', async () => {
    await pull({ notes: ok(buildServerNoteRow('a', { updated_at: T0 })) });
    const half = { data: [buildServerNoteRow('c', { updated_at: T2 })], error: new Error('page 2 down') };
    await pull({ notes: half });
    expect(await db.notes.get('c')).toBeDefined();
    const { since } = await pull({ notes: ok(buildServerNoteRow('b', { updated_at: T1 })) });
    expect(since.notes).toBe(T0);
    expect(await db.notes.get('b')).toBeDefined();
  });

  it('does not move when a sent tag is marked synced', async () => {
    await pull({ tags: ok(tag('a', T0)) });
    await db.tags.update('a', { lastSyncedAt: Date.parse(T2), serverUpdatedAt: Date.parse(T2) });
    expect((await pull({ tags: ok(tag('b', T1)) })).since.tags).toBe(T0);
    expect((await pull({})).since.tags).toBe(T1);
  });

  it('keeps a tag renamed here while the tags were on their way', async () => {
    await pull({ tags: ok(tag('a', T0)) });
    await pull({ tags: ok({ ...tag('a', T1), name: 'there' }) }, () => db.tags.update('a', { name: 'here', syncStatus: 'pending' }));
    expect(await db.tags.get('a')).toMatchObject({ name: 'here', syncStatus: 'pending' });
  });

  it('does not bring back a tag whose delete still waits', async () => {
    await db.syncQueue.add(buildEntry({ operation: 'delete', entityType: 'tag', entityId: 'a' }));
    await pull({ tags: ok(tag('a', T1), tag('b', T1)) });
    expect((await db.tags.toArray()).map(({ id }) => id)).toEqual(['b']);
  });

  it('does not put an older row over one that came live during the pull', async () => {
    const live = buildSyncedLocalNote('a', {
      syncStatus: 'synced', contentHash: 'newer', confirmedContentHash: 'newer', lastSyncedAt: Date.parse(T2), serverUpdatedAt: Date.parse(T2),
    });
    await db.notes.put(live);
    await pull({ notes: ok(buildServerNoteRow('a', { updated_at: T1 })) });
    expect(await db.notes.get('a')).toEqual(live);
  });

  it('starts over after the cursors are reset', async () => {
    await pull({ notes: ok(buildServerNoteRow('a', { updated_at: T0 })), tags: ok(tag('a', T0)) });
    expect((await pull({})).since).toEqual({ notes: T0, tags: T0 });
    await invalidateSyncPullCursors(TEST_USER_ID);
    expect((await pull({})).since).toEqual({ notes: null, tags: null });
  });
});

describe('fullSync', () => {
  beforeEach(async () => {
    resetSyncTestState();
    await clearTestDb('notes', 'tags', 'syncQueue');
  });

  afterEach(async () => {
    clearSyncState();
    resumeSync();
    await clearTestDb('notes', 'tags', 'syncQueue');
  });

  it('should combine pull and push results', async () => {
    const serverNote = {
      id: 'full-sync-note',
      title: '',
      content: '',
      pinned: false,
      deleted_at: null,
      created_at: '2026-01-10T00:00:00Z',
      updated_at: '2026-01-15T00:00:00Z',
      ...encryptedServerFields('full-sync-note'),
    };

    // Pull phase: return 1 note
    mockFetchAllPaginated
      .mockResolvedValueOnce({ data: [serverNote], error: null }) // notes pull
      .mockResolvedValueOnce({ data: [{ id: 'full-sync-note' }], error: null }) // notes membership
      .mockResolvedValueOnce({ data: [], error: null }) // tags pull
      .mockResolvedValueOnce({ data: [], error: null }); // tags membership

    // Push phase: empty queue
    mockGetPendingSyncQueue.mockResolvedValue([]);

    const result = await fullSync(TEST_USER_ID);

    expect(result.pulled.notes).toBe(1);
    expect(result.pulled.tags).toBe(0);
    expect(result.processed).toBe(0); // empty push queue
    expect(result.pullErrors).toHaveLength(0);
  });

  it('reports sync activity until a deferred full sync completes', async () => {
    const pullGate = createDeferred<{ data: never[]; error: null }>();
    mockFetchAllPaginated
      .mockReturnValueOnce(pullGate.promise)
      .mockResolvedValueOnce({ data: [], error: null })
      .mockResolvedValueOnce({ data: [], error: null })
      .mockResolvedValueOnce({ data: [], error: null });
    mockGetPendingSyncQueue.mockResolvedValue([]);

    const run = fullSync(TEST_USER_ID);
    expect(isSyncInProgress()).toBe(true);
    await vi.waitFor(() => expect(mockFetchAllPaginated).toHaveBeenCalledTimes(1));
    expect(isSyncInProgress()).toBe(true);

    pullGate.resolve({ data: [], error: null });
    await run;

    expect(isSyncInProgress()).toBe(false);
  });

  it('holds queue ownership continuously across the full-sync pull and push phases', async () => {
    const pullGate = createDeferred<{ data: never[]; error: null }>();
    const fullSyncPushGate = createDeferred<SyncQueueEntry[]>();
    const concurrentQueueGate = createDeferred<SyncQueueEntry[]>();
    const queueOrder: string[] = [];

    mockFetchAllPaginated
      .mockReturnValueOnce(pullGate.promise)
      .mockResolvedValueOnce({ data: [], error: null })
      .mockResolvedValueOnce({ data: [], error: null })
      .mockResolvedValueOnce({ data: [], error: null });
    mockGetPendingSyncQueue
      .mockImplementationOnce(async () => {
        queueOrder.push('full-sync-push');
        return fullSyncPushGate.promise;
      })
      .mockImplementationOnce(async () => {
        queueOrder.push('concurrent-queue');
        return concurrentQueueGate.promise;
      });

    const fullRun = fullSync(TEST_USER_ID);
    await vi.waitFor(() => expect(mockFetchAllPaginated).toHaveBeenCalledTimes(1));

    const concurrentQueueRun = processQueue(TEST_USER_ID);
    await Promise.resolve();
    expect(mockGetPendingSyncQueue).not.toHaveBeenCalled();

    pullGate.resolve({ data: [], error: null });
    await vi.waitFor(() => expect(mockGetPendingSyncQueue).toHaveBeenCalledTimes(1));
    expect(queueOrder).toEqual(['full-sync-push']);

    // Keep the full-sync push open long enough to prove the concurrent public
    // queue run cannot enter in a lock gap between pull and push.
    await Promise.resolve();
    expect(mockGetPendingSyncQueue).toHaveBeenCalledTimes(1);

    fullSyncPushGate.resolve([]);
    await fullRun;
    await vi.waitFor(() => expect(mockGetPendingSyncQueue).toHaveBeenCalledTimes(2));
    expect(isSyncInProgress()).toBe(true);

    concurrentQueueGate.resolve([]);
    await concurrentQueueRun;

    expect(queueOrder).toEqual(['full-sync-push', 'concurrent-queue']);
    expect(isSyncInProgress()).toBe(false);
  });
});
