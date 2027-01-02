import 'fake-indexeddb/auto';
import { act, cleanup, renderHook } from '@testing-library/react';
import { afterAll, afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import Dexie from 'dexie';
import { getOfflineDb, type LocalNote } from '../lib/offlineDb';
import type { ConflictInfo, FullSyncResult, SyncResult } from '../services/syncEngine';
import type { DerivedKeys } from '../lib/encryption';

const hookMocks = vi.hoisted(() => ({
  user: { id: 'test-user-sync-engine-hook' } as { id: string } | null,
  isHydrating: false,
  isOnline: true,
  reconnectListeners: new Set<() => void>(),
  fullSync: vi.fn<(userId: string) => Promise<FullSyncResult>>(),
  processQueue: vi.fn<(userId: string) => Promise<SyncResult>>(),
}));

// A resolution only changes this device. The sync push sends the choice.
vi.mock('../lib/supabase', () => ({
  supabase: {
    from: () => { throw new Error('resolveConflict must not call the server'); },
  },
}));

vi.mock('../contexts/AuthContext', () => ({
  useAuth: () => ({ user: hookMocks.user, isHydrating: hookMocks.isHydrating }),
}));

vi.mock('./useNetworkStatus', () => ({
  useNetworkStatus: () => ({
    isOnline: hookMocks.isOnline,
    onReconnect: (cb: () => void) => {
      hookMocks.reconnectListeners.add(cb);
      return () => { hookMocks.reconnectListeners.delete(cb); };
    },
  }),
}));

vi.mock('../services/syncEngine', async (original) => ({
  ...(await original<typeof import('../services/syncEngine')>()),
  fullSync: (...args: [string]) => hookMocks.fullSync(...args),
  processQueue: (...args: [string]) => hookMocks.processQueue(...args),
}));

vi.mock('../lib/encryption', () => ({
  decryptNote: vi.fn().mockResolvedValue({
    title: 'Copied draft',
    content: '<p>Keep me as a copy</p>',
  }),
  encryptNote: vi.fn().mockResolvedValue({
    ciphertext: 'ciphertext-copy',
    iv: 'iv-copy',
    version: 1,
    contentHash: 'hash-copy',
  }),
}));

const TEST_USER_ID = 'test-user-sync-engine-conflicts';
const TEST_KEYS = {
  encryptionKey: {} as CryptoKey,
  hashKey: {} as CryptoKey,
  salt: new Uint8Array(16),
  rawEncryptionKey: new Uint8Array(32),
  rawHashKey: new Uint8Array(32),
} satisfies DerivedKeys;

function buildHardDeleteConflict(localNote: LocalNote): ConflictInfo {
  const now = new Date().toISOString();

  return {
    entityType: 'note',
    entityId: localNote.id,
    localVersion: localNote,
    serverVersion: {
      id: localNote.id,
      user_id: localNote.userId,
      title: localNote.title,
      content: localNote.content,
      pinned: localNote.pinned,
      deleted_at: now,
      created_at: new Date(localNote.createdAt).toISOString(),
      updated_at: now,
      encrypted_payload: localNote.encryptedPayload,
      encryption_iv: localNote.encryptionIv,
      encryption_version: localNote.encryptionVersion,
      content_hash: localNote.contentHash,
      hard_deleted: true,
    },
  };
}

function buildUpdateConflict(localNote: LocalNote): ConflictInfo {
  const serverUpdatedAt = new Date(localNote.localUpdatedAt + 1000).toISOString();

  return {
    entityType: 'note',
    entityId: localNote.id,
    localVersion: localNote,
    serverVersion: {
      id: localNote.id,
      user_id: localNote.userId,
      title: '',
      content: '',
      pinned: false,
      deleted_at: null,
      created_at: new Date(localNote.createdAt).toISOString(),
      updated_at: serverUpdatedAt,
      encrypted_payload: `server-${localNote.encryptedPayload}`,
      encryption_iv: `server-${localNote.encryptionIv}`,
      encryption_version: 1,
      content_hash: `server-${localNote.contentHash}`,
    },
  };
}

describe('resolveConflict hard-delete handling', () => {
  beforeEach(async () => {
    vi.clearAllMocks();

    const db = getOfflineDb(TEST_USER_ID);
    await db.notes.clear();
    await db.noteTags.clear();
    await db.syncQueue.clear();
    await db.tags.clear();
    await db.conflicts.clear();
  });

  afterAll(async () => {
    const db = getOfflineDb(TEST_USER_ID);
    db.close();
    await Dexie.delete(db.name);
  });

  it('requeues a hard-deleted note as a create when keeping the local version offline', async () => {
    const { resolveConflict } = await import('./useSyncEngine');
    const db = getOfflineDb(TEST_USER_ID);
    const now = Date.now();
    const localNote: LocalNote = {
      id: 'note-hard-delete-local',
      userId: TEST_USER_ID,
      title: '',
      content: '',
      pinned: true,
      deletedAt: null,
      createdAt: now - 5000,
      updatedAt: now,
      syncStatus: 'conflict',
      lastSyncedAt: now - 10000,
      serverUpdatedAt: now - 10000,
      localUpdatedAt: now,
      encryptedPayload: 'ciphertext-hard-delete-local',
      encryptionIv: 'iv-hard-delete-local',
      encryptionVersion: 1,
      contentHash: 'hash-hard-delete-local',
    };

    await db.notes.add(localNote);
    await db.noteTags.add({
      noteId: localNote.id,
      tagId: 'tag-1',
      syncStatus: 'synced',
      lastSyncedAt: now - 10000,
    });
    await db.syncQueue.add({
      clientMutationId: 'stale-update',
      operation: 'update',
      entityType: 'note',
      entityId: localNote.id,
      payload: {
        title: '',
        content: '',
        pinned: localNote.pinned,
        encrypted_payload: localNote.encryptedPayload,
        encryption_iv: localNote.encryptionIv,
        encryption_version: localNote.encryptionVersion,
        content_hash: localNote.contentHash,
      },
      createdAt: now - 1000,
      retryCount: 3,
      status: 'blocked',
    });

    const onlineSpy = vi.spyOn(window.navigator, 'onLine', 'get').mockReturnValue(false);
    await resolveConflict(TEST_USER_ID, buildHardDeleteConflict(localNote), 'local');
    onlineSpy.mockRestore();

    const stored = await db.notes.get(localNote.id);
    expect(stored?.syncStatus).toBe('pending');

    const queue = await db.syncQueue.orderBy('createdAt').toArray();
    expect(queue).toHaveLength(2);
    expect(queue.find((entry) => entry.entityType === 'note' && entry.operation === 'create')).toBeTruthy();
    expect(queue.find((entry) => entry.entityType === 'noteTag' && entry.operation === 'add_tag')).toBeTruthy();
    expect(queue.find((entry) => entry.operation === 'update')).toBeUndefined();

    const restoredTagLink = await db.noteTags.where('[noteId+tagId]').equals([localNote.id, 'tag-1']).first();
    expect(restoredTagLink?.syncStatus).toBe('pending');
  }, 10000);

  it('fully removes the original note when keeping the deleted server version', async () => {
    const { resolveConflict } = await import('./useSyncEngine');
    const db = getOfflineDb(TEST_USER_ID);
    const now = Date.now();
    const localNote: LocalNote = {
      id: 'note-hard-delete-server',
      userId: TEST_USER_ID,
      title: '',
      content: '',
      pinned: false,
      deletedAt: null,
      createdAt: now - 5000,
      updatedAt: now,
      syncStatus: 'conflict',
      lastSyncedAt: now - 10000,
      serverUpdatedAt: now - 10000,
      localUpdatedAt: now,
      encryptedPayload: 'ciphertext-hard-delete-server',
      encryptionIv: 'iv-hard-delete-server',
      encryptionVersion: 1,
      contentHash: 'hash-hard-delete-server',
    };

    await db.notes.add(localNote);
    await db.noteTags.add({
      noteId: localNote.id,
      tagId: 'tag-2',
      syncStatus: 'synced',
      lastSyncedAt: now - 10000,
    });
    await db.syncQueue.add({
      clientMutationId: 'stale-update-server',
      operation: 'update',
      entityType: 'note',
      entityId: localNote.id,
      payload: {
        title: '',
        content: '',
        encrypted_payload: localNote.encryptedPayload,
        encryption_iv: localNote.encryptionIv,
        encryption_version: localNote.encryptionVersion,
        content_hash: localNote.contentHash,
      },
      createdAt: now - 1000,
      retryCount: 1,
      status: 'blocked',
    });

    await resolveConflict(TEST_USER_ID, buildHardDeleteConflict(localNote), 'server');

    const stored = await db.notes.get(localNote.id);
    expect(stored).toBeUndefined();

    const noteTags = await db.noteTags.where('noteId').equals(localNote.id).toArray();
    expect(noteTags).toHaveLength(0);

    const queue = await db.syncQueue.toArray();
    expect(queue).toHaveLength(0);
  });

  it('creates a copy and removes the deleted original when keeping both after a hard delete', async () => {
    const { resolveConflict } = await import('./useSyncEngine');
    const db = getOfflineDb(TEST_USER_ID);
    const now = Date.now();
    const localNote: LocalNote = {
      id: 'note-hard-delete-both',
      userId: TEST_USER_ID,
      title: '',
      content: '',
      pinned: true,
      deletedAt: null,
      createdAt: now - 5000,
      updatedAt: now,
      syncStatus: 'conflict',
      lastSyncedAt: now - 10000,
      serverUpdatedAt: now - 10000,
      localUpdatedAt: now,
      encryptedPayload: 'ciphertext-hard-delete-both',
      encryptionIv: 'iv-hard-delete-both',
      encryptionVersion: 1,
      contentHash: 'hash-hard-delete-both',
    };

    await db.notes.add(localNote);
    await db.noteTags.add({
      noteId: localNote.id,
      tagId: 'tag-copy',
      syncStatus: 'synced',
      lastSyncedAt: now - 10000,
    });
    await db.syncQueue.add({
      clientMutationId: 'stale-update-both',
      operation: 'update',
      entityType: 'note',
      entityId: localNote.id,
      payload: {
        title: '',
        content: '',
        encrypted_payload: localNote.encryptedPayload,
        encryption_iv: localNote.encryptionIv,
        encryption_version: localNote.encryptionVersion,
        content_hash: localNote.contentHash,
      },
      createdAt: now - 1000,
      retryCount: 1,
      status: 'blocked',
    });

    await resolveConflict(TEST_USER_ID, buildHardDeleteConflict(localNote), 'both', TEST_KEYS);

    const original = await db.notes.get(localNote.id);
    expect(original).toBeUndefined();

    const notes = await db.notes.toArray();
    expect(notes).toHaveLength(1);
    expect(notes[0]).toMatchObject({
      title: '',
      content: '',
      syncStatus: 'pending',
      userId: TEST_USER_ID,
      encryptedPayload: 'ciphertext-copy',
      encryptionIv: 'iv-copy',
      encryptionVersion: 1,
      contentHash: 'hash-copy',
    });
    expect(notes[0].id).not.toBe(localNote.id);

    const queue = await db.syncQueue.toArray();
    expect(queue).toHaveLength(1);
    expect(queue[0]).toMatchObject({
      operation: 'create',
      entityType: 'note',
      entityId: notes[0].id,
    });

    const originalNoteTags = await db.noteTags.where('noteId').equals(localNote.id).toArray();
    expect(originalNoteTags).toHaveLength(0);
  });

  it('replaces stale note writes with the server version when accepting it', async () => {
    const { resolveConflict } = await import('./useSyncEngine');
    const db = getOfflineDb(TEST_USER_ID);
    const now = Date.now();
    const localNote: LocalNote = {
      id: 'note-update-server',
      userId: TEST_USER_ID,
      title: '',
      content: '',
      pinned: true,
      deletedAt: null,
      createdAt: now - 5000,
      updatedAt: now,
      syncStatus: 'conflict',
      lastSyncedAt: now - 10000,
      serverUpdatedAt: now - 10000,
      localUpdatedAt: now,
      encryptedPayload: 'ciphertext-update-server',
      encryptionIv: 'iv-update-server',
      encryptionVersion: 1,
      contentHash: 'hash-update-server',
    };
    await db.notes.add(localNote);
    await db.syncQueue.bulkAdd([
      {
        clientMutationId: 'stale-blocked-update',
        operation: 'update',
        entityType: 'note',
        entityId: localNote.id,
        payload: { content_hash: 'stale-hash' },
        createdAt: now - 2000,
        retryCount: 5,
        status: 'blocked',
      },
      {
        clientMutationId: 'stale-pending-pin',
        operation: 'pin',
        entityType: 'note',
        entityId: localNote.id,
        payload: { pinned: true },
        createdAt: now - 1000,
        retryCount: 0,
        status: 'pending',
      },
      {
        clientMutationId: 'independent-tag-write',
        operation: 'add_tag',
        entityType: 'noteTag',
        entityId: `${localNote.id}:tag-kept`,
        payload: { noteId: localNote.id, tagId: 'tag-kept' },
        createdAt: now,
        retryCount: 0,
        status: 'pending',
      },
    ]);
    const conflict = buildUpdateConflict(localNote);

    await resolveConflict(TEST_USER_ID, conflict, 'server', TEST_KEYS);

    const originalWrites = await db.syncQueue
      .filter((entry) => entry.entityType === 'note' && entry.entityId === localNote.id)
      .toArray();
    expect(originalWrites).toHaveLength(1);
    expect(originalWrites[0]).toMatchObject({
      operation: 'update',
      status: 'pending',
      payload: { content_hash: conflict.serverVersion.content_hash },
    });
    expect(await db.syncQueue.get({ clientMutationId: 'independent-tag-write' })).toBeDefined();
    expect(await db.notes.get(localNote.id)).toMatchObject({
      syncStatus: 'pending',
      contentHash: conflict.serverVersion.content_hash,
      confirmedContentHash: conflict.serverVersion.content_hash,
    });
  });

  it('replaces stale writes with only the selected local version while offline', async () => {
    const { resolveConflict } = await import('./useSyncEngine');
    const db = getOfflineDb(TEST_USER_ID);
    const now = Date.now();
    const localNote: LocalNote = {
      id: 'note-update-local',
      userId: TEST_USER_ID,
      title: '',
      content: '',
      pinned: true,
      deletedAt: null,
      createdAt: now - 5000,
      updatedAt: now,
      syncStatus: 'conflict',
      lastSyncedAt: now - 10000,
      serverUpdatedAt: now - 10000,
      localUpdatedAt: now,
      encryptedPayload: 'ciphertext-update-local',
      encryptionIv: 'iv-update-local',
      encryptionVersion: 1,
      contentHash: 'hash-update-local',
    };
    await db.notes.add(localNote);
    await db.syncQueue.bulkAdd([
      {
        clientMutationId: 'stale-local-update',
        operation: 'update',
        entityType: 'note',
        entityId: localNote.id,
        payload: { content_hash: 'older-hash' },
        createdAt: now - 2000,
        retryCount: 5,
        status: 'blocked',
      },
      {
        clientMutationId: 'stale-local-soft-delete',
        operation: 'soft_delete',
        entityType: 'note',
        entityId: localNote.id,
        payload: { deletedAt: new Date(now - 1000).toISOString() },
        createdAt: now - 1000,
        retryCount: 0,
        status: 'pending',
      },
    ]);

    const onlineSpy = vi.spyOn(window.navigator, 'onLine', 'get').mockReturnValue(false);
    await resolveConflict(TEST_USER_ID, buildUpdateConflict(localNote), 'local', TEST_KEYS);
    onlineSpy.mockRestore();

    const originalWrites = await db.syncQueue
      .filter((entry) => entry.entityType === 'note' && entry.entityId === localNote.id)
      .toArray();
    expect(originalWrites).toHaveLength(1);
    expect(originalWrites[0]).toMatchObject({
      operation: 'update',
      status: 'pending',
      retryCount: 0,
      payload: {
        encrypted_payload: localNote.encryptedPayload,
        content_hash: localNote.contentHash,
      },
    });
    expect((await db.notes.get(localNote.id))?.syncStatus).toBe('pending');
  });

  // A realtime soft delete refused over unsynced edits becomes a conflict whose server
  // version is faded. Keeping this device's version must un-fade the server row too,
  // or the server keeps the note faded while this device shows it in the library.
  it('restores a faded server note when keeping the local version of a soft-delete conflict', async () => {
    const { resolveConflict } = await import('./useSyncEngine');
    const db = getOfflineDb(TEST_USER_ID);
    const now = Date.now();
    const localNote: LocalNote = {
      id: 'note-soft-delete-local',
      userId: TEST_USER_ID,
      title: '',
      content: '',
      pinned: false,
      deletedAt: null,
      createdAt: now - 5000,
      updatedAt: now,
      syncStatus: 'conflict',
      lastSyncedAt: now - 10000,
      serverUpdatedAt: now - 10000,
      localUpdatedAt: now,
      encryptedPayload: 'ciphertext-soft-delete-local',
      encryptionIv: 'iv-soft-delete-local',
      encryptionVersion: 1,
      contentHash: 'hash-soft-delete-local',
    };
    await db.notes.add(localNote);
    const conflict = buildUpdateConflict(localNote);
    if (conflict.entityType !== 'note') throw new Error('expected a note conflict');
    conflict.serverVersion.deleted_at = new Date(now - 500).toISOString();

    const onlineSpy = vi.spyOn(window.navigator, 'onLine', 'get').mockReturnValue(false);
    await resolveConflict(TEST_USER_ID, conflict, 'local', TEST_KEYS);
    onlineSpy.mockRestore();

    const writes = await db.syncQueue
      .filter((entry) => entry.entityType === 'note' && entry.entityId === localNote.id)
      .toArray();
    expect(writes).toHaveLength(1);
    expect(writes[0].payload).toMatchObject({ deleted_at: null, encrypted_payload: localNote.encryptedPayload });
    expect((await db.notes.get(localNote.id))?.deletedAt).toBeNull();
  });

  it.each(['local', 'server'] as const)(
    'queues the chosen %s version on top of the server version the reader saw',
    async (choice) => {
      const { resolveConflict } = await import('./useSyncEngine');
      const db = getOfflineDb(TEST_USER_ID);
      const now = Date.now();
      const localNote: LocalNote = {
        id: `note-zero-row-${choice}`,
        userId: TEST_USER_ID,
        title: '',
        content: '',
        pinned: false,
        deletedAt: null,
        createdAt: now - 5000,
        updatedAt: now,
        syncStatus: 'conflict',
        lastSyncedAt: now - 10000,
        serverUpdatedAt: now - 10000,
        localUpdatedAt: now,
        encryptedPayload: 'ciphertext-zero-row',
        encryptionIv: 'iv-zero-row',
        encryptionVersion: 1,
        contentHash: 'hash-zero-row',
      };
      await db.notes.add(localNote);
      const conflict = buildUpdateConflict(localNote);
      if (conflict.entityType !== 'note') throw new Error('expected a note conflict');
      const chosen = choice === 'local'
        ? { encrypted_payload: localNote.encryptedPayload, encryption_iv: localNote.encryptionIv, content_hash: localNote.contentHash }
        : {
          encrypted_payload: conflict.serverVersion.encrypted_payload,
          encryption_iv: conflict.serverVersion.encryption_iv,
          content_hash: conflict.serverVersion.content_hash,
        };

      await resolveConflict(TEST_USER_ID, conflict, choice, TEST_KEYS);

      const writes = await db.syncQueue
        .filter((entry) => entry.entityType === 'note' && entry.entityId === localNote.id)
        .toArray();
      expect(writes).toHaveLength(1);
      expect(writes[0]).toMatchObject({ operation: 'update', status: 'pending', payload: chosen });
      expect(await db.notes.get(localNote.id)).toMatchObject({
        syncStatus: 'pending',
        encryptedPayload: chosen.encrypted_payload,
        lastSyncedAt: Date.parse(conflict.serverVersion.updated_at),
        confirmedContentHash: conflict.serverVersion.content_hash,
      });
    },
  );

  it('replaces writes of the original and adds the copy when keeping both', async () => {
    const { resolveConflict } = await import('./useSyncEngine');
    const db = getOfflineDb(TEST_USER_ID);
    const now = Date.now();
    const localNote: LocalNote = {
      id: 'note-update-both',
      userId: TEST_USER_ID,
      title: '',
      content: '',
      pinned: true,
      deletedAt: null,
      createdAt: now - 5000,
      updatedAt: now,
      syncStatus: 'conflict',
      lastSyncedAt: now - 10000,
      serverUpdatedAt: now - 10000,
      localUpdatedAt: now,
      encryptedPayload: 'ciphertext-update-both',
      encryptionIv: 'iv-update-both',
      encryptionVersion: 1,
      contentHash: 'hash-update-both',
    };
    await db.notes.add(localNote);
    await db.syncQueue.add({
      clientMutationId: 'stale-both-update',
      operation: 'update',
      entityType: 'note',
      entityId: localNote.id,
      payload: { content_hash: 'stale-both-hash' },
      createdAt: now - 1000,
      retryCount: 2,
      status: 'pending',
    });
    const conflict = buildUpdateConflict(localNote);

    await resolveConflict(TEST_USER_ID, conflict, 'both', TEST_KEYS);

    const queue = await db.syncQueue.toArray();
    const original = queue.filter((entry) => entry.entityId === localNote.id);
    expect(original).toHaveLength(1);
    expect(original[0].payload).toMatchObject({ content_hash: conflict.serverVersion.content_hash });
    const others = queue.filter((entry) => entry.entityId !== localNote.id);
    expect(others).toHaveLength(1);
    expect(others[0]).toMatchObject({ operation: 'create', entityType: 'note' });
    expect(await db.notes.get(localNote.id)).toMatchObject({
      syncStatus: 'pending',
      contentHash: conflict.serverVersion.content_hash,
      confirmedContentHash: conflict.serverVersion.content_hash,
    });
  });
});

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

const EMPTY_PUSH: SyncResult = {
  processed: 0,
  failed: 0,
  blocked: 0,
  conflicts: 0,
  errors: [],
};

const EMPTY_FULL: FullSyncResult = {
  ...EMPTY_PUSH,
  pulled: { notes: 0, tags: 0 },
  deleted: { notes: 0, tags: 0 },
  pullErrors: [],
};

describe('useSyncEngine triggerPush and re-run latch', () => {
  const HOOK_USER = 'test-user-sync-engine-hook';

  beforeEach(async () => {
    vi.clearAllMocks();
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'setInterval', 'clearInterval'] });
    hookMocks.user = { id: HOOK_USER };
    hookMocks.isHydrating = false;
    hookMocks.isOnline = true;
    hookMocks.reconnectListeners.clear();
    hookMocks.fullSync.mockResolvedValue(EMPTY_FULL);
    hookMocks.processQueue.mockResolvedValue(EMPTY_PUSH);

    const db = getOfflineDb(HOOK_USER);
    await Promise.all([db.notes.clear(), db.syncQueue.clear(), db.conflicts.clear()]);
  });

  afterEach(() => {
    cleanup();
    vi.useRealTimers();
    vi.restoreAllMocks();
  });

  afterAll(async () => {
    const db = getOfflineDb(HOOK_USER);
    db.close();
    await Dexie.delete(db.name);
  });

  it('triggerPush calls processQueue (not fullSync) and fires onSyncComplete when processed > 0', async () => {
    const { useSyncEngine } = await import('./useSyncEngine');
    const onSyncComplete = vi.fn();
    const onSyncPullComplete = vi.fn();
    hookMocks.processQueue.mockResolvedValueOnce({ ...EMPTY_PUSH, processed: 2 });

    const { result } = renderHook(() => useSyncEngine(onSyncComplete, onSyncPullComplete));

    let response: Awaited<ReturnType<typeof result.current.triggerPush>> | undefined;
    await act(async () => {
      response = await result.current.triggerPush();
    });

    expect(hookMocks.processQueue).toHaveBeenCalledExactlyOnceWith(HOOK_USER);
    expect(hookMocks.fullSync).not.toHaveBeenCalled();
    expect(response?.outcome).toBe('ok');
    expect(response?.result?.processed).toBe(2);
    expect(onSyncComplete).toHaveBeenCalledOnce();
    expect(onSyncPullComplete).not.toHaveBeenCalled();
    expect(result.current.lastResult?.processed).toBe(2);
    expect(result.current.lastSyncAt).toBeInstanceOf(Date);
  });

  it('triggerPush fires onSyncComplete when conflicts > 0 even if processed === 0', async () => {
    const { useSyncEngine } = await import('./useSyncEngine');
    const onSyncComplete = vi.fn();
    hookMocks.processQueue.mockResolvedValueOnce({ ...EMPTY_PUSH, conflicts: 1 });

    const { result } = renderHook(() => useSyncEngine(onSyncComplete));

    await act(async () => {
      await result.current.triggerPush();
    });

    expect(hookMocks.processQueue).toHaveBeenCalledOnce();
    expect(hookMocks.fullSync).not.toHaveBeenCalled();
    expect(onSyncComplete).toHaveBeenCalledOnce();
  });

  it('triggerPush does NOT fire onSyncComplete when processed === 0 and conflicts === 0', async () => {
    const { useSyncEngine } = await import('./useSyncEngine');
    const onSyncComplete = vi.fn();
    hookMocks.processQueue.mockResolvedValueOnce(EMPTY_PUSH);

    const { result } = renderHook(() => useSyncEngine(onSyncComplete));

    await act(async () => {
      await result.current.triggerPush();
    });

    expect(hookMocks.processQueue).toHaveBeenCalledOnce();
    expect(onSyncComplete).not.toHaveBeenCalled();
  });

  it('triggerPush maps failed or blocked push entries to partial outcome', async () => {
    const { useSyncEngine } = await import('./useSyncEngine');
    hookMocks.processQueue.mockResolvedValueOnce({ ...EMPTY_PUSH, failed: 1 });

    const { result } = renderHook(() => useSyncEngine());

    let response: Awaited<ReturnType<typeof result.current.triggerPush>> | undefined;
    await act(async () => {
      response = await result.current.triggerPush();
    });

    expect(response?.outcome).toBe('partial');
  });

  it('triggerPush does nothing when offline, signed out, or hydrating', async () => {
    const { useSyncEngine } = await import('./useSyncEngine');

    hookMocks.isOnline = false;
    const { result, rerender } = renderHook(() => useSyncEngine());
    await act(async () => {
      expect(await result.current.triggerPush()).toEqual({ outcome: 'offline' });
    });

    hookMocks.isOnline = true;
    hookMocks.user = null;
    rerender();
    await act(async () => {
      expect(await result.current.triggerPush()).toEqual({ outcome: 'offline' });
    });

    hookMocks.user = { id: HOOK_USER };
    hookMocks.isHydrating = true;
    rerender();
    await act(async () => {
      expect(await result.current.triggerPush()).toEqual({ outcome: 'offline' });
    });

    expect(hookMocks.processQueue).not.toHaveBeenCalled();
    expect(hookMocks.fullSync).not.toHaveBeenCalled();
  });

  it('upgrades the re-run latch when triggerSync is called while triggerPush is in flight and returns the fullSync outcome', async () => {
    const { useSyncEngine } = await import('./useSyncEngine');
    const firstPush = deferred<SyncResult>();
    const followUpFull = deferred<FullSyncResult>();
    hookMocks.processQueue.mockReturnValueOnce(firstPush.promise);
    hookMocks.fullSync.mockReturnValueOnce(followUpFull.promise);

    const { result } = renderHook(() => useSyncEngine());

    let pushPromise!: Promise<{ outcome: string }>;
    let syncPromise!: Promise<{ outcome: string }>;
    let syncSettled = false;
    act(() => {
      pushPromise = result.current.triggerPush();
    });
    expect(hookMocks.processQueue).toHaveBeenCalledOnce();
    expect(hookMocks.fullSync).not.toHaveBeenCalled();

    // Request a full sync while the push is still in flight.
    act(() => {
      syncPromise = result.current.triggerSync().then((res) => {
        syncSettled = true;
        return res;
      });
    });

    // Push completes cleanly, but triggerSync must wait for the follow-up fullSync.
    await act(async () => {
      firstPush.resolve({ ...EMPTY_PUSH, processed: 1 });
      const pushRes = await pushPromise;
      expect(pushRes.outcome).toBe('ok');
    });
    expect(hookMocks.fullSync).toHaveBeenCalledExactlyOnceWith(HOOK_USER);
    expect(syncSettled).toBe(false);

    // Follow-up fullSync fails both data pulls: triggerSync caller gets 'error', not push's 'ok'.
    let syncOutcome: string | undefined;
    await act(async () => {
      followUpFull.resolve({
        ...EMPTY_FULL,
        pullErrors: [
          { entity: 'notes', operation: 'data', message: 'boom' },
          { entity: 'tags', operation: 'data', message: 'boom' },
        ],
      });
      syncOutcome = (await syncPromise).outcome;
    });

    // Advance past the 100ms re-run window to verify no redundant second fullSync fires.
    await act(async () => {
      await vi.advanceTimersByTimeAsync(150);
    });

    expect(syncOutcome).toBe('error');
    expect(hookMocks.fullSync).toHaveBeenCalledExactlyOnceWith(HOOK_USER);
    expect(hookMocks.processQueue).toHaveBeenCalledOnce();
  });

  it('upgrades a push latch to fullSync while an earlier fullSync is in flight', async () => {
    const { useSyncEngine } = await import('./useSyncEngine');
    const firstFull = deferred<FullSyncResult>();
    hookMocks.fullSync
      .mockReturnValueOnce(firstFull.promise)
      .mockResolvedValueOnce(EMPTY_FULL);

    const { result } = renderHook(() => useSyncEngine());

    let firstPromise!: Promise<unknown>;
    act(() => {
      firstPromise = result.current.triggerSync();
    });
    expect(hookMocks.fullSync).toHaveBeenCalledOnce();

    // First latch 'push', then upgrade to 'full', then request 'push' again (must stay 'full').
    act(() => {
      void result.current.triggerPush();
      void result.current.triggerSync();
      void result.current.triggerPush();
    });

    await act(async () => {
      firstFull.resolve(EMPTY_FULL);
      await firstPromise;
    });

    await act(async () => {
      await vi.advanceTimersByTimeAsync(150);
    });

    expect(hookMocks.fullSync).toHaveBeenCalledTimes(2);
    expect(hookMocks.processQueue).not.toHaveBeenCalled();
  });

  it('keeps fullSync queued when triggerPush is called after triggerSync is already latched', async () => {
    const { useSyncEngine } = await import('./useSyncEngine');
    const firstPush = deferred<SyncResult>();
    hookMocks.processQueue.mockReturnValueOnce(firstPush.promise);

    const { result } = renderHook(() => useSyncEngine());

    let pushPromise!: Promise<unknown>;
    act(() => {
      pushPromise = result.current.triggerPush();
    });

    // Request fullSync, then request push while fullSync is latched.
    act(() => {
      void result.current.triggerSync();
      void result.current.triggerPush();
    });

    await act(async () => {
      firstPush.resolve(EMPTY_PUSH);
      await pushPromise;
    });

    await act(async () => {
      await vi.advanceTimersByTimeAsync(150);
    });

    // Must run fullSync (never downgraded to push-only).
    expect(hookMocks.fullSync).toHaveBeenCalledExactlyOnceWith(HOOK_USER);
    expect(hookMocks.processQueue).toHaveBeenCalledOnce();
  });

  it('re-runs push-only when triggerPush is called while another triggerPush is in flight', async () => {
    const { useSyncEngine } = await import('./useSyncEngine');
    const firstPush = deferred<SyncResult>();
    hookMocks.processQueue
      .mockReturnValueOnce(firstPush.promise)
      .mockResolvedValueOnce({ ...EMPTY_PUSH, processed: 1 });

    const { result } = renderHook(() => useSyncEngine());

    let pushPromise!: Promise<unknown>;
    act(() => {
      pushPromise = result.current.triggerPush();
    });
    act(() => {
      void result.current.triggerPush();
    });

    await act(async () => {
      firstPush.resolve({ ...EMPTY_PUSH, processed: 1 });
      await pushPromise;
    });

    await act(async () => {
      await vi.advanceTimersByTimeAsync(150);
    });

    expect(hookMocks.processQueue).toHaveBeenCalledTimes(2);
    expect(hookMocks.fullSync).not.toHaveBeenCalled();
  });

  it('does not drop the 60s periodic fullSync when a push is in flight', async () => {
    const { useSyncEngine } = await import('./useSyncEngine');
    const { result } = renderHook(() => useSyncEngine());

    // Settle initial 2s startup fullSync.
    await act(async () => {
      await vi.advanceTimersByTimeAsync(2500);
    });
    expect(hookMocks.fullSync).toHaveBeenCalledOnce();
    hookMocks.fullSync.mockClear();

    // Advance to just before the 60s tick, start a push, and let the 60s tick fire during it.
    await act(async () => {
      await vi.advanceTimersByTimeAsync(57_000);
    });
    const inFlightPush = deferred<SyncResult>();
    hookMocks.processQueue.mockReturnValueOnce(inFlightPush.promise);

    let pushPromise!: Promise<unknown>;
    act(() => {
      pushPromise = result.current.triggerPush();
    });
    await act(async () => {
      await vi.advanceTimersByTimeAsync(1000);
    });
    expect(hookMocks.fullSync).not.toHaveBeenCalled();

    await act(async () => {
      inFlightPush.resolve(EMPTY_PUSH);
      await pushPromise;
      await vi.advanceTimersByTimeAsync(150);
    });

    expect(hookMocks.fullSync).toHaveBeenCalledExactlyOnceWith(HOOK_USER);
  });

  it('cancels a latched re-run and suppresses callbacks if the user signs out mid-push', async () => {
    const { useSyncEngine } = await import('./useSyncEngine');
    const onSyncComplete = vi.fn();
    const inFlightPush = deferred<SyncResult>();
    hookMocks.processQueue.mockReturnValueOnce(inFlightPush.promise);

    const { result, rerender } = renderHook(() => useSyncEngine(onSyncComplete));

    let pushPromise!: Promise<unknown>;
    act(() => {
      pushPromise = result.current.triggerPush();
      void result.current.triggerSync();
    });

    hookMocks.user = null;
    rerender();

    await act(async () => {
      inFlightPush.resolve({ ...EMPTY_PUSH, processed: 1 });
      await pushPromise;
      await vi.advanceTimersByTimeAsync(200);
    });

    expect(onSyncComplete).not.toHaveBeenCalled();
    expect(hookMocks.fullSync).not.toHaveBeenCalled();
  });

  it('keeps reconnect sync on fullSync rather than processQueue', async () => {
    const { useSyncEngine } = await import('./useSyncEngine');
    renderHook(() => useSyncEngine());

    act(() => {
      hookMocks.reconnectListeners.forEach((cb) => cb());
    });
    await act(async () => {
      await vi.advanceTimersByTimeAsync(1100);
    });

    expect(hookMocks.fullSync).toHaveBeenCalledExactlyOnceWith(HOOK_USER);
    expect(hookMocks.processQueue).not.toHaveBeenCalled();
  });
});
