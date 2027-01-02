import { act, renderHook, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { DerivedKeys } from '../lib/encryption';
import type { Note, Tag } from '../types';

const mocks = vi.hoisted(() => ({
  fadedIds: new Set<string>(),
  onNoteInsert: undefined as ((note: Note) => void) | undefined,
  onNoteUpdate: undefined as ((note: Note) => void) | undefined,
  onNoteDelete: undefined as ((id: string) => void) | undefined,
  onSyncPullComplete: undefined as (() => void) | undefined,
  onSyncComplete: undefined as (() => Promise<void> | void) | undefined,
  fetchDecryptedNotes: vi.fn(),
  cleanupExpiredFadedNotes: vi.fn(),
  countFadedNotesOffline: vi.fn(),
  upsertNoteFromServer: vi.fn(),
  deleteNoteFromServer: vi.fn(),
  recordRefusedSoftDelete: vi.fn(),
  reportConflict: vi.fn(),
  decryptNoteFromServer: vi.fn(),
}));

vi.mock('../services/notes', () => ({
  cleanupExpiredFadedNotes: mocks.cleanupExpiredFadedNotes,
  subscribeToNotes: (
    _userId: string,
    onInsert: (note: Note) => void,
    onUpdate: (note: Note) => void,
    onDelete: (id: string) => void
  ) => {
    mocks.onNoteInsert = onInsert;
    mocks.onNoteUpdate = onUpdate;
    mocks.onNoteDelete = onDelete;
    return vi.fn();
  },
}));
vi.mock('../services/tags', () => ({ subscribeToTags: () => vi.fn() }));
vi.mock('../services/offlineNotes', () => ({
  countFadedNotesOffline: mocks.countFadedNotesOffline,
  upsertNoteFromServer: mocks.upsertNoteFromServer,
  deleteNoteFromServer: mocks.deleteNoteFromServer,
  recordRefusedSoftDelete: mocks.recordRefusedSoftDelete,
  upsertTagFromServer: vi.fn(),
  deleteTagFromServer: vi.fn(),
}));
vi.mock('../services/encryptedNotes', () => ({
  fetchDecryptedNotes: mocks.fetchDecryptedNotes,
  decryptNoteFromServer: mocks.decryptNoteFromServer,
}));
vi.mock('../services/offlineTags', () => ({ fetchTagsOffline: vi.fn().mockResolvedValue([]) }));
vi.mock('../services/noteTagSync', () => ({ subscribeToNoteTags: () => vi.fn() }));
vi.mock('./useStoragePersistence', () => ({ useStoragePersistence: vi.fn() }));
vi.mock('./useSyncEngine', () => ({
  useSyncEngine: (onSyncComplete?: () => Promise<void> | void, onSyncPullComplete?: () => void) => {
    mocks.onSyncComplete = onSyncComplete;
    mocks.onSyncPullComplete = onSyncPullComplete;
    return { conflicts: [], removeConflict: vi.fn(), triggerSync: vi.fn(), triggerPush: vi.fn() };
  },
}));
vi.mock('../services/syncEngine', () => ({
  invalidateSyncPullCursors: vi.fn(),
  reportConflict: mocks.reportConflict,
}));
vi.mock('../utils/reliabilityTelemetry', () => ({ reportReliabilityIssue: vi.fn() }));

import { useNotesSync } from './useNotesSync';
import { fetchTagsOffline } from '../services/offlineTags';

const KEYS = {
  encryptionKey: {} as CryptoKey,
  hashKey: {} as CryptoKey,
  salt: new Uint8Array(16),
  rawEncryptionKey: new Uint8Array(32),
  rawHashKey: new Uint8Array(32),
} satisfies DerivedKeys;

function serverNote(id: string, deletedAt: Date | null): Note {
  const now = new Date();
  return {
    id, userId: 'faded-count-user', title: '', content: '', pinned: false, tags: [], deletedAt,
    createdAt: now, updatedAt: now, syncStatus: 'synced', encryptedPayload: 'ciphertext',
    encryptionIv: 'iv', encryptionVersion: 1, contentHash: `hash-${id}`,
  };
}

const settleRealtimeRecount = () => new Promise((resolve) => setTimeout(resolve, 200));

describe('useNotesSync faded count', () => {
  beforeEach(() => {
    vi.useRealTimers();
    vi.clearAllMocks();
    mocks.fetchDecryptedNotes.mockResolvedValue([]);
    mocks.fadedIds.clear();
    mocks.fadedIds.add('already-faded');
    mocks.fadedIds.add('expired');
    mocks.onNoteUpdate = undefined;
    mocks.onSyncPullComplete = undefined;
    mocks.cleanupExpiredFadedNotes.mockResolvedValue(0);
    mocks.countFadedNotesOffline.mockImplementation(async () => mocks.fadedIds.size);
    mocks.upsertNoteFromServer.mockImplementation(async (_userId: string, note: Note) => {
      if (note.deletedAt) mocks.fadedIds.add(note.id);
      else mocks.fadedIds.delete(note.id);
      return true;
    });
    mocks.deleteNoteFromServer.mockResolvedValue({ deleted: true });
  });

  it('equals the faded list length through local changes, realtime events, sync pulls, and expiry cleanup', async () => {
    const { result, rerender } = renderHook(
      ({ isHydrating }) => useNotesSync({
        userId: 'faded-count-user', keys: KEYS, isHydrating,
        openNoteIdRef: { current: null }, onOpenNoteRemoved: vi.fn(),
      }),
      { initialProps: { isHydrating: false } }
    );

    await waitFor(() => expect(result.current.fadedNotesCount).toBe(mocks.fadedIds.size));

    // useNoteActions updates IndexedDB before calling this public recount callback.
    mocks.fadedIds.add('local');
    await result.current.refreshFadedNotesCount();
    await waitFor(() => expect(result.current.fadedNotesCount).toBe(mocks.fadedIds.size));

    // Undo follows the same path and never subtracts a stale optimistic value.
    mocks.fadedIds.delete('local');
    await result.current.refreshFadedNotesCount();
    await waitFor(() => expect(result.current.fadedNotesCount).toBe(mocks.fadedIds.size));

    // A duplicate remote delete remains one member of the faded list.
    act(() => { mocks.onNoteUpdate?.(serverNote('already-faded', new Date())); });
    await settleRealtimeRecount();
    await waitFor(() => expect(result.current.fadedNotesCount).toBe(mocks.fadedIds.size));

    // A remote restore the client never saw faded cannot drive the badge negative.
    act(() => { mocks.onNoteUpdate?.(serverNote('remote-restore', null)); });
    await settleRealtimeRecount();
    await waitFor(() => expect(result.current.fadedNotesCount).toBe(mocks.fadedIds.size));
    expect(result.current.fadedNotesCount).toBeGreaterThanOrEqual(0);

    // A pull can change the persisted list without emitting a realtime event.
    mocks.fadedIds.add('pulled-faded');
    act(() => { mocks.onSyncPullComplete?.(); });
    await settleRealtimeRecount();
    await waitFor(() => expect(result.current.fadedNotesCount).toBe(mocks.fadedIds.size));

    mocks.cleanupExpiredFadedNotes.mockImplementation(async () => {
      mocks.fadedIds.delete('expired');
      return 1;
    });
    rerender({ isHydrating: true });
    rerender({ isHydrating: false });
    await waitFor(() => expect(result.current.fadedNotesCount).toBe(mocks.fadedIds.size));
    expect(result.current.fadedNotesCount).toBe(2);
  });
});

// Issue #205: the hook reports that the open note left; App decides whether to close
// it. These pin which events report, and that the faded count is unaffected.
describe('useNotesSync open-note removal', () => {
  beforeEach(() => {
    vi.useRealTimers();
    vi.clearAllMocks();
    mocks.fetchDecryptedNotes.mockResolvedValue([]);
    mocks.fadedIds.clear();
    mocks.cleanupExpiredFadedNotes.mockResolvedValue(0);
    mocks.countFadedNotesOffline.mockImplementation(async () => mocks.fadedIds.size);
    mocks.upsertNoteFromServer.mockImplementation(async (_userId: string, note: Note) => {
      if (note.deletedAt) mocks.fadedIds.add(note.id);
      else mocks.fadedIds.delete(note.id);
      return true;
    });
    mocks.deleteNoteFromServer.mockResolvedValue({ deleted: true });
  });

  function setup(openNoteId: string | null) {
    const onOpenNoteRemoved = vi.fn();
    const hook = renderHook(() => useNotesSync({
      userId: 'faded-count-user', keys: KEYS, isHydrating: false,
      openNoteIdRef: { current: openNoteId }, onOpenNoteRemoved,
    }));
    return { ...hook, onOpenNoteRemoved };
  }

  it('reports a soft delete of the open note with its id, and keeps the faded count', async () => {
    const { result, onOpenNoteRemoved } = setup('open');
    await waitFor(() => expect(mocks.onNoteUpdate).toBeDefined());
    act(() => { mocks.onNoteUpdate?.(serverNote('open', new Date())); });
    await waitFor(() => expect(onOpenNoteRemoved).toHaveBeenCalledWith('open'));
    await settleRealtimeRecount();
    await waitFor(() => expect(result.current.fadedNotesCount).toBe(1));
  });

  it('reports a hard delete of the open note with its id', async () => {
    const { onOpenNoteRemoved } = setup('open');
    await waitFor(() => expect(mocks.onNoteDelete).toBeDefined());
    act(() => { mocks.onNoteDelete?.('open'); });
    await waitFor(() => expect(onOpenNoteRemoved).toHaveBeenCalledWith('open'));
  });

  it('does not report a delete of a different note', async () => {
    const { onOpenNoteRemoved } = setup('open');
    await waitFor(() => expect(mocks.onNoteUpdate).toBeDefined());
    act(() => { mocks.onNoteUpdate?.(serverNote('other', new Date())); });
    act(() => { mocks.onNoteDelete?.('other'); });
    await settleRealtimeRecount();
    expect(onOpenNoteRemoved).not.toHaveBeenCalled();
  });

  it('does not report an ordinary update to the open note, such as its own echo', async () => {
    const { onOpenNoteRemoved } = setup('open');
    await waitFor(() => expect(mocks.onNoteUpdate).toBeDefined());
    act(() => { mocks.onNoteUpdate?.(serverNote('open', null)); });
    await settleRealtimeRecount();
    expect(onOpenNoteRemoved).not.toHaveBeenCalled();
  });

  it('does not report a hard delete that conflicts with local work', async () => {
    mocks.deleteNoteFromServer.mockResolvedValue({ deleted: false, localNote: {
      id: 'open', userId: 'faded-count-user', title: '', content: '', pinned: false, deletedAt: null,
      createdAt: 0, updatedAt: 0, syncStatus: 'conflict',
    } });
    const { onOpenNoteRemoved } = setup('open');
    await waitFor(() => expect(mocks.onNoteDelete).toBeDefined());
    act(() => { mocks.onNoteDelete?.('open'); });
    await settleRealtimeRecount();
    expect(onOpenNoteRemoved).not.toHaveBeenCalled();
  });
});

// A realtime update is shown only when IndexedDB took it. The server echoes each of
// the writer's saves; an echo of an older save, arriving after newer words were saved
// locally, is refused by upsertNoteFromServer. Showing it anyway handed the Editor the
// older text, which replaced the document and dropped the caret to the end of the note.
describe('useNotesSync realtime update of a note with newer local words', () => {
  const local = { ...serverNote('open', null), content: '<ul><li><p>photo to </p></li></ul><p></p>', syncStatus: 'pending' as const };
  const olderEcho = { ...serverNote('open', null), content: '<ul><li><p>photo to</p></li></ul><p></p>' };

  beforeEach(() => {
    vi.useRealTimers();
    vi.clearAllMocks();
    mocks.cleanupExpiredFadedNotes.mockResolvedValue(0);
    mocks.countFadedNotesOffline.mockResolvedValue(0);
    mocks.fetchDecryptedNotes.mockResolvedValue([local]);
    mocks.onNoteUpdate = undefined;
    mocks.decryptNoteFromServer.mockImplementation(async (note: Note) => note);
  });

  let onOpenNoteRemoved: ReturnType<typeof vi.fn>;

  async function setup() {
    // Stable across renders, as App's are; a new ref each render re-runs the load.
    const openNoteIdRef = { current: 'open' };
    onOpenNoteRemoved = vi.fn();
    const hook = renderHook(() => useNotesSync({
      userId: 'faded-count-user', keys: KEYS, isHydrating: false, openNoteIdRef, onOpenNoteRemoved,
    }));
    await waitFor(() => expect(hook.result.current.loading).toBe(false));
    await waitFor(() => expect(mocks.onNoteUpdate).toBeDefined());
    return hook;
  }

  it('keeps the newer local words on screen when IndexedDB refused the server row', async () => {
    mocks.upsertNoteFromServer.mockResolvedValue(false);
    const { result } = await setup();
    act(() => { mocks.onNoteUpdate?.(olderEcho); });
    await settleRealtimeRecount();
    expect(mocks.upsertNoteFromServer).toHaveBeenCalledTimes(1);
    expect(result.current.notes[0].content).toBe(local.content);
  });

  it('still shows a server row that IndexedDB applied', async () => {
    mocks.upsertNoteFromServer.mockResolvedValue(true);
    const { result } = await setup();
    const remote = { ...serverNote('open', null), content: '<p>from the other device</p>' };
    act(() => { mocks.onNoteUpdate?.(remote); });
    await waitFor(() => expect(result.current.notes[0].content).toBe(remote.content));
  });

  // A late insert of a note that is faded by now is refused, and must not show the note.
  it.each([[false, 1], [true, 2]])('an insert IndexedDB answers with %s leaves %i notes on screen', async (applied, count) => {
    mocks.upsertNoteFromServer.mockResolvedValue(applied);
    const { result } = await setup();
    act(() => { mocks.onNoteInsert?.(serverNote('late', null)); });
    await settleRealtimeRecount();
    expect(mocks.upsertNoteFromServer).toHaveBeenCalledTimes(1);
    expect(result.current.notes).toHaveLength(count);
  });

  // A soft delete from another device, refused because this device has newer unsynced
  // words, must not hide the note or close the editor: IndexedDB still holds the words.
  it('keeps a refused soft delete on screen as a conflict and leaves the editor open', async () => {
    mocks.upsertNoteFromServer.mockResolvedValue(false);
    mocks.recordRefusedSoftDelete.mockResolvedValue({ conflict: true, localNote: {
      id: 'open', userId: 'faded-count-user', title: '', content: '', pinned: false, deletedAt: null,
      createdAt: 0, updatedAt: 0, syncStatus: 'conflict', encryptedPayload: 'local-ciphertext',
    } });
    const { result } = await setup();
    const fadedElsewhere = new Date();
    act(() => { mocks.onNoteUpdate?.({ ...olderEcho, deletedAt: fadedElsewhere }); });
    await waitFor(() => expect(mocks.reportConflict).toHaveBeenCalledTimes(1));
    expect(mocks.recordRefusedSoftDelete).toHaveBeenCalledWith(
      'faded-count-user', expect.objectContaining({ id: 'open', deleted_at: fadedElsewhere.toISOString() })
    );
    expect(result.current.notes).toHaveLength(1);
    expect(result.current.notes[0].content).toBe(local.content);
    expect(result.current.notes[0].syncStatus).toBe('conflict');
    const conflict = mocks.reportConflict.mock.calls[0][0];
    expect(conflict.entityId).toBe('open');
    expect(conflict.localVersion.encryptedPayload).toBe('local-ciphertext');
    expect(conflict.serverVersion.deleted_at).toBe(fadedElsewhere.toISOString());
    expect(conflict.serverVersion.hard_deleted).not.toBe(true);
    expect(conflict.serverVersion.encrypted_payload).toBe('ciphertext');
    expect(onOpenNoteRemoved).not.toHaveBeenCalled();
  });

  // The echo of this device's own fade, arriving after Undo restored the note, is also
  // refused. It is not a conflict, and the restored note stays where it is.
  it('ignores a refused soft delete that is not a conflict', async () => {
    mocks.upsertNoteFromServer.mockResolvedValue(false);
    mocks.recordRefusedSoftDelete.mockResolvedValue({ conflict: false });
    const { result } = await setup();
    act(() => { mocks.onNoteUpdate?.({ ...olderEcho, deletedAt: new Date() }); });
    await waitFor(() => expect(mocks.recordRefusedSoftDelete).toHaveBeenCalledTimes(1));
    await settleRealtimeRecount();
    expect(result.current.notes).toHaveLength(1);
    expect(result.current.notes[0].syncStatus).toBe('pending');
    expect(mocks.reportConflict).not.toHaveBeenCalled();
    expect(onOpenNoteRemoved).not.toHaveBeenCalled();
  });

  it('still removes the note and closes the editor for a soft delete IndexedDB applied', async () => {
    mocks.upsertNoteFromServer.mockResolvedValue(true);
    const { result } = await setup();
    act(() => { mocks.onNoteUpdate?.({ ...olderEcho, deletedAt: new Date() }); });
    await waitFor(() => expect(onOpenNoteRemoved).toHaveBeenCalledWith('open'));
    expect(result.current.notes).toHaveLength(0);
    expect(mocks.recordRefusedSoftDelete).not.toHaveBeenCalled();
    expect(mocks.reportConflict).not.toHaveBeenCalled();
  });
});

// A sync refresh reads IndexedDB, decrypts every note, then replaces the list. A note
// created while that read was in flight is in IndexedDB and on screen, but not in the
// snapshot. Applying the snapshot dropped it, and App then closed the editor with
// "That note is no longer here."
describe('useNotesSync refresh after a sync', () => {
  beforeEach(() => {
    vi.useRealTimers();
    vi.clearAllMocks();
    mocks.cleanupExpiredFadedNotes.mockResolvedValue(0);
    mocks.countFadedNotesOffline.mockResolvedValue(0);
    mocks.deleteNoteFromServer.mockResolvedValue({ deleted: true });
  });

  function deferred<T>() {
    let resolve!: (value: T) => void;
    const promise = new Promise<T>((r) => { resolve = r; });
    return { promise, resolve };
  }

  async function setup(initial: Note[]) {
    mocks.fetchDecryptedNotes.mockResolvedValue(initial);
    const openNoteIdRef = { current: null };
    const onOpenNoteRemoved = vi.fn();
    const renders: string[][] = [];
    const hook = renderHook(() => {
      const sync = useNotesSync({
        userId: 'faded-count-user', keys: KEYS, isHydrating: false,
        openNoteIdRef, onOpenNoteRemoved,
      });
      renders.push(sync.notes.map((n) => n.id));
      return sync;
    });
    await waitFor(() => expect(hook.result.current.loading).toBe(false));
    expect(hook.result.current.notes.map((n) => n.id)).toEqual(initial.map((n) => n.id));
    expect(mocks.fetchDecryptedNotes).toHaveBeenCalledTimes(1);
    return { ...hook, renders };
  }

  const ids = (notes: Note[]) => notes.map((n) => n.id).sort();

  it('keeps a note created while the refresh was reading', async () => {
    const existing = serverNote('existing', null);
    const created = serverNote('created', null);
    const { result, renders } = await setup([existing]);

    // The refresh reads IndexedDB before the new note is written.
    const staleRead = deferred<Note[]>();
    mocks.fetchDecryptedNotes.mockReturnValueOnce(staleRead.promise);
    // Any later read sees the note, because the create wrote it first.
    mocks.fetchDecryptedNotes.mockResolvedValue([created, existing]);
    let refresh!: Promise<void> | void;
    act(() => { refresh = mocks.onSyncComplete?.(); });

    // handleNewNote: written to IndexedDB, then added to the list.
    act(() => { result.current.setNotes((prev) => [created, ...prev]); });
    const firstRenderWithNote = renders.length - 1;
    expect(renders[firstRenderWithNote]).toContain('created');

    await act(async () => {
      staleRead.resolve([existing]);
      await refresh;
    });

    await waitFor(() => expect(mocks.fetchDecryptedNotes).toHaveBeenCalledTimes(3));
    await waitFor(() => expect(ids(result.current.notes)).toEqual(['created', 'existing']));
    // Never dropped, not even for one render: one render without it is enough for
    // App to fire `missingNoteId`.
    for (const ids of renders.slice(firstRenderWithNote)) expect(ids).toContain('created');
  });

  it('does not let an older refresh overwrite a newer one', async () => {
    const existing = serverNote('existing', null);
    const pulled = serverNote('pulled', null);
    const { result } = await setup([existing]);

    const older = deferred<Note[]>();
    const newer = deferred<Note[]>();
    mocks.fetchDecryptedNotes.mockReturnValueOnce(older.promise).mockReturnValueOnce(newer.promise);
    let first!: Promise<void> | void;
    let second!: Promise<void> | void;
    act(() => { first = mocks.onSyncComplete?.(); });
    act(() => { second = mocks.onSyncComplete?.(); });

    await act(async () => {
      newer.resolve([pulled, existing]);
      await second;
    });
    expect(ids(result.current.notes)).toEqual(['existing', 'pulled']);

    await act(async () => {
      older.resolve([existing]);
      await first;
    });
    expect(ids(result.current.notes)).toEqual(['existing', 'pulled']);
  });

  // Where it should still fire: a note deleted on another device and removed by the
  // pull leaves the list, so App still says it is no longer here.
  it('still removes a note the pull deleted when nothing changed locally', async () => {
    const existing = serverNote('existing', null);
    const gone = serverNote('gone', null);
    const { result } = await setup([gone, existing]);

    mocks.fetchDecryptedNotes.mockResolvedValue([existing]);
    await act(async () => { await mocks.onSyncComplete?.(); });

    expect(ids(result.current.notes)).toEqual(['existing']);
  });

  it('does not bring back a note deleted elsewhere while the refresh was reading', async () => {
    const existing = serverNote('existing', null);
    const gone = serverNote('gone', null);
    const { result } = await setup([gone, existing]);

    const staleRead = deferred<Note[]>();
    mocks.fetchDecryptedNotes.mockReturnValueOnce(staleRead.promise);
    mocks.fetchDecryptedNotes.mockResolvedValue([existing]);
    let refresh!: Promise<void> | void;
    act(() => { refresh = mocks.onSyncComplete?.(); });

    act(() => { mocks.onNoteDelete?.('gone'); });
    await waitFor(() => expect(ids(result.current.notes)).toEqual(['existing']));

    await act(async () => {
      staleRead.resolve([gone, existing]);
      await refresh;
    });
    expect(ids(result.current.notes)).toEqual(['existing']);
  });

  // handleNoteUpdate and handleTogglePin change the list before IndexedDB. A read
  // taken in that gap holds the old copy, and applySavedNote will not repair it.
  it('does not apply a read taken while a tracked local write was landing', async () => {
    const existing = serverNote('existing', null);
    const { result, renders } = await setup([existing]);

    // The refresh reads IndexedDB before the pin is written.
    const staleRead = deferred<Note[]>();
    mocks.fetchDecryptedNotes.mockReturnValueOnce(staleRead.promise);
    let refresh!: Promise<void> | void;
    act(() => { refresh = mocks.onSyncComplete?.(); });

    let finishWrite!: () => void;
    const write = new Promise<void>((r) => { finishWrite = r; });
    let tracked!: Promise<void>;
    act(() => {
      tracked = result.current.applyOptimistic((prev) => prev.map((n) => ({ ...n, pinned: true })), () => write);
    });
    const pinnedFrom = renders.length - 1;

    // The stale read lands while the write is still in flight: the refresh waits.
    await act(async () => { staleRead.resolve([existing]); });
    expect(result.current.notes[0].pinned).toBe(true);

    mocks.fetchDecryptedNotes.mockResolvedValue([{ ...existing, pinned: true }]);
    await act(async () => {
      finishWrite();
      await tracked;
      await refresh;
    });

    expect(result.current.notes[0].pinned).toBe(true);
    for (const ids of renders.slice(pinnedFrom)) expect(ids).toEqual(['existing']);
  });

  it('does not put notes back after the vault locks mid-refresh', async () => {
    mocks.fetchDecryptedNotes.mockResolvedValue([serverNote('secret', null)]);
    const openNoteIdRef = { current: null };
    const { result, rerender } = renderHook(({ keys }: { keys: DerivedKeys | null }) => useNotesSync({
      userId: 'faded-count-user', keys, isHydrating: false, openNoteIdRef, onOpenNoteRemoved: vi.fn(),
    }), { initialProps: { keys: KEYS as DerivedKeys | null } });
    await waitFor(() => expect(result.current.notes).toHaveLength(1));

    const inFlight = deferred<Note[]>();
    mocks.fetchDecryptedNotes.mockReturnValueOnce(inFlight.promise);
    let refresh!: Promise<void> | void;
    act(() => { refresh = mocks.onSyncComplete?.(); });
    rerender({ keys: null });
    await waitFor(() => expect(result.current.notes).toEqual([]));

    await act(async () => {
      inFlight.resolve([serverNote('secret', null)]);
      await refresh;
    });
    await new Promise((r) => setTimeout(r, 50));
    expect(result.current.notes).toEqual([]);
    // No retry read with the old keys either.
    expect(mocks.fetchDecryptedNotes).toHaveBeenCalledTimes(2);
  });

  it('does not let a refresh from before a lock cancel the one after unlock', async () => {
    const existing = serverNote('existing', null);
    const pulled = serverNote('pulled', null);
    mocks.fetchDecryptedNotes.mockResolvedValue([existing]);
    const openNoteIdRef = { current: null };
    const { result, rerender } = renderHook(({ keys }: { keys: DerivedKeys | null }) => useNotesSync({
      userId: 'faded-count-user', keys, isHydrating: false, openNoteIdRef, onOpenNoteRemoved: vi.fn(),
    }), { initialProps: { keys: KEYS as DerivedKeys | null } });
    await waitFor(() => expect(result.current.loading).toBe(false));
    const refreshBeforeLock = mocks.onSyncComplete;

    rerender({ keys: null });
    rerender({ keys: { ...KEYS } });
    await waitFor(() => expect(result.current.loading).toBe(false));

    const currentRead = deferred<Note[]>();
    mocks.fetchDecryptedNotes.mockReturnValueOnce(currentRead.promise);
    let refresh!: Promise<void> | void;
    act(() => { refresh = mocks.onSyncComplete?.(); });
    // A timer set before the lock fires now, holding the old keys.
    await act(async () => { await refreshBeforeLock?.(); });

    await act(async () => {
      currentRead.resolve([pulled, existing]);
      await refresh;
    });
    expect(result.current.notes.map((n) => n.id).sort()).toEqual(['existing', 'pulled']);
  });

  it('backs off instead of re-reading when local changes keep landing', async () => {
    const existing = serverNote('existing', null);
    const { result } = await setup([existing]);
    mocks.fetchDecryptedNotes.mockClear();
    // Every read sees the list change underneath it, as with steady typing.
    mocks.fetchDecryptedNotes.mockImplementation(async () => {
      result.current.setNotes((prev) => [...prev]);
      return [existing];
    });

    await act(async () => { await mocks.onSyncComplete?.(); });
    expect(mocks.fetchDecryptedNotes).toHaveBeenCalledTimes(3);

    // The first deferral waits 300ms, not the usual 150ms.
    await new Promise((r) => setTimeout(r, 200));
    expect(mocks.fetchDecryptedNotes).toHaveBeenCalledTimes(3);
  });

  it('does not apply a refresh for a user who has since signed out', async () => {
    mocks.fetchDecryptedNotes.mockResolvedValue([serverNote('mine', null)]);
    const openNoteIdRef = { current: null };
    const { result, rerender } = renderHook(({ userId }: { userId: string | undefined }) => useNotesSync({
      userId, keys: KEYS, isHydrating: false, openNoteIdRef, onOpenNoteRemoved: vi.fn(),
    }), { initialProps: { userId: 'faded-count-user' as string | undefined } });
    await waitFor(() => expect(result.current.notes).toHaveLength(1));

    const staleRead = deferred<Note[]>();
    mocks.fetchDecryptedNotes.mockReturnValueOnce(staleRead.promise);
    let refresh!: Promise<void> | void;
    act(() => { refresh = mocks.onSyncComplete?.(); });
    rerender({ userId: undefined });
    await waitFor(() => expect(result.current.notes).toEqual([]));

    await act(async () => {
      staleRead.resolve([serverNote('mine', null)]);
      await refresh;
    });
    expect(result.current.notes).toEqual([]);
  });

  it('still removes a pulled delete after retrying past a local change', async () => {
    const existing = serverNote('existing', null);
    const gone = serverNote('gone', null);
    const { result } = await setup([gone, existing]);

    const staleRead = deferred<Note[]>();
    mocks.fetchDecryptedNotes.mockReturnValueOnce(staleRead.promise);
    mocks.fetchDecryptedNotes.mockResolvedValue([{ ...existing, title: 'edited' }]);
    let refresh!: Promise<void> | void;
    act(() => { refresh = mocks.onSyncComplete?.(); });
    act(() => {
      result.current.setNotes((prev) => prev.map((n) => (n.id === 'existing' ? { ...n, title: 'edited' } : n)));
    });
    await act(async () => {
      staleRead.resolve([existing]);
      await refresh;
    });

    await waitFor(() => expect(ids(result.current.notes)).toEqual(['existing']));
    expect(result.current.notes[0].title).toBe('edited');
  });
});

// The app stops waiting for a slow first download after 10 seconds and opens. The list was
// then read before the notes came, and a sync that finds nothing new does not reload it (#493).
describe('useNotesSync when a first download ends late', () => {
  beforeEach(() => {
    vi.useRealTimers();
    vi.clearAllMocks();
    mocks.cleanupExpiredFadedNotes.mockResolvedValue(0);
    mocks.countFadedNotesOffline.mockResolvedValue(0);
    mocks.fetchDecryptedNotes.mockResolvedValue([]);
    vi.mocked(fetchTagsOffline).mockResolvedValue([]);
  });

  const openNoteIdRef = { current: null };
  const onOpenNoteRemoved = vi.fn();
  type Props = { userId?: string; keys: DerivedKeys | null; lateDownloads: number };
  const mount = (initialProps: Props) => renderHook(
    (props: Props) => useNotesSync({ ...props, isHydrating: false, openNoteIdRef, onOpenNoteRemoved }),
    { initialProps }
  );
  const downloaded = () => {
    mocks.fetchDecryptedNotes.mockResolvedValue([serverNote('downloaded', null)]);
    mocks.countFadedNotesOffline.mockResolvedValue(3);
    vi.mocked(fetchTagsOffline).mockResolvedValue([{ id: 't', name: 'tag', color: 'stone', createdAt: new Date() }]);
  };

  it('shows its notes, tags and faded count', async () => {
    const { result, rerender } = mount({ userId: 'u', keys: KEYS, lateDownloads: 0 });
    await waitFor(() => expect(result.current.loading).toBe(false));
    expect(result.current.notes).toEqual([]);

    downloaded();
    rerender({ userId: 'u', keys: KEYS, lateDownloads: 1 });

    await waitFor(() => expect(result.current.notes.map((note) => note.id)).toEqual(['downloaded']));
    await waitFor(() => expect(result.current.tags).toHaveLength(1));
    await waitFor(() => expect(result.current.fadedNotesCount).toBe(3));
  });

  it('reads the list once for it, not again on each unlock', async () => {
    const { result, rerender } = mount({ userId: 'u', keys: KEYS, lateDownloads: 1 });
    await waitFor(() => expect(result.current.loading).toBe(false));
    await settleRealtimeRecount();
    expect(mocks.fetchDecryptedNotes).toHaveBeenCalledTimes(1);

    rerender({ userId: 'u', keys: { ...KEYS }, lateDownloads: 1 });
    await settleRealtimeRecount();
    expect(mocks.fetchDecryptedNotes).toHaveBeenCalledTimes(2);
  });

  it('reads nothing while the vault is locked, and the unlock shows the notes', async () => {
    const { result, rerender } = mount({ userId: 'u', keys: null, lateDownloads: 0 });
    downloaded();
    rerender({ userId: 'u', keys: null, lateDownloads: 1 });
    await settleRealtimeRecount();
    expect(mocks.fetchDecryptedNotes).not.toHaveBeenCalled();

    rerender({ userId: 'u', keys: KEYS, lateDownloads: 1 });
    await waitFor(() => expect(result.current.notes).toHaveLength(1));
  });
});

// A reload restores the session before the vault keys. With no keys the hook reported
// "loaded, no notes"; on the render where the keys arrived it still said so, because
// the effect that starts the fetch runs after that render. App read it as "the open
// note is missing" and left the note.
describe('useNotesSync loading when the keys arrive', () => {
  beforeEach(() => {
    vi.useRealTimers();
    vi.clearAllMocks();
    mocks.cleanupExpiredFadedNotes.mockResolvedValue(0);
    mocks.countFadedNotesOffline.mockResolvedValue(0);
  });

  it('never reports loaded with keys before the notes for those keys are read', async () => {
    const open = serverNote('open', null);
    let resolveRead!: (notes: Note[]) => void;
    mocks.fetchDecryptedNotes.mockReturnValue(new Promise<Note[]>((r) => { resolveRead = r; }));
    const openNoteIdRef = { current: 'open' };
    const onOpenNoteRemoved = vi.fn();
    const renders: { hasKeys: boolean; loading: boolean; ids: string[] }[] = [];
    const { result, rerender } = renderHook(({ keys }: { keys: DerivedKeys | null }) => {
      const sync = useNotesSync({
        userId: 'faded-count-user', keys, isHydrating: false, openNoteIdRef, onOpenNoteRemoved,
      });
      renders.push({ hasKeys: keys !== null, loading: sync.loading, ids: sync.notes.map((n) => n.id) });
      return sync;
    }, { initialProps: { keys: null as DerivedKeys | null } });

    await waitFor(() => expect(result.current.loading).toBe(false));
    rerender({ keys: KEYS });
    await act(async () => { resolveRead([open]); });
    await waitFor(() => expect(result.current.notes.map((n) => n.id)).toEqual(['open']));

    // What App's missingNoteId tests: unlocked, not loading, and the note not there.
    const falseMissing = renders.filter((r) => r.hasKeys && !r.loading && !r.ids.includes('open'));
    expect(falseMissing).toEqual([]);
  });

  it('still reports loaded once the read for those keys finishes without the note', async () => {
    mocks.fetchDecryptedNotes.mockResolvedValue([]);
    const openNoteIdRef = { current: 'gone' };
    const { result, rerender } = renderHook(({ keys }: { keys: DerivedKeys | null }) => useNotesSync({
      userId: 'faded-count-user', keys, isHydrating: false, openNoteIdRef, onOpenNoteRemoved: vi.fn(),
    }), { initialProps: { keys: null as DerivedKeys | null } });
    await waitFor(() => expect(result.current.loading).toBe(false));
    rerender({ keys: KEYS });
    await waitFor(() => expect(mocks.fetchDecryptedNotes).toHaveBeenCalled());
    await waitFor(() => expect(result.current.loading).toBe(false));
    expect(result.current.notes).toEqual([]);
  });
});

describe('useNotesSync tags reload (issue #304)', () => {
  const FIRST_READ_REF = { current: null };
  const FIRST_READ_ON_REMOVED = vi.fn();
  beforeEach(() => {
    vi.useRealTimers();
    vi.clearAllMocks();
    mocks.cleanupExpiredFadedNotes.mockResolvedValue(0);
    mocks.countFadedNotesOffline.mockResolvedValue(0);
    mocks.fetchDecryptedNotes.mockResolvedValue([]);
    vi.mocked(fetchTagsOffline).mockResolvedValue([]);
  });

  function tag(id: string, name = id): Tag {
    return { id, name, color: 'forest', createdAt: new Date() };
  }

  function deferred<T>() {
    let resolve!: (value: T) => void;
    const promise = new Promise<T>((r) => { resolve = r; });
    return { promise, resolve };
  }

  async function setup(initialTags: Tag[]) {
    vi.mocked(fetchTagsOffline).mockResolvedValue(initialTags);
    const openNoteIdRef = { current: null };
    const onOpenNoteRemoved = vi.fn();
    const hook = renderHook(() => useNotesSync({
      userId: 'faded-count-user', keys: KEYS, isHydrating: false,
      openNoteIdRef, onOpenNoteRemoved,
    }));
    await waitFor(() => expect(hook.result.current.loading).toBe(false));
    await waitFor(() => expect(names(hook.result.current.tags)).toEqual(initialTags.map((t) => t.name).sort()));
    return hook;
  }

  const names = (tags: Tag[]) => tags.map((t) => t.name).sort();

  // Starts a reload whose first tags read is held until `resolve`. Later reads
  // return `later`, which is IndexedDB after the concurrent write.
  async function reloadWithHeldTagsRead(
    result: { current: ReturnType<typeof useNotesSync> },
    later: Tag[],
  ) {
    const held = deferred<Tag[]>();
    vi.mocked(fetchTagsOffline).mockReturnValueOnce(held.promise).mockResolvedValue(later);
    const callsBefore = vi.mocked(fetchTagsOffline).mock.calls.length;
    let reload!: Promise<unknown>;
    act(() => { reload = result.current.reloadFromStorage(); });
    await waitFor(() => expect(vi.mocked(fetchTagsOffline).mock.calls.length).toBe(callsBefore + 1));
    return { held, reload };
  }

  it('keeps a tag created while the reload was reading tags', async () => {
    const a = tag('a');
    const created = tag('created');
    const { result } = await setup([a]);
    const { held, reload } = await reloadWithHeldTagsRead(result, [a, created]);

    // handleSaveTag: written to IndexedDB, then added to the list.
    act(() => { result.current.setTags((prev) => [...prev, created]); });
    await act(async () => {
      held.resolve([a]);
      await reload;
    });

    expect(names(result.current.tags)).toEqual(['a', 'created']);
  });

  it('keeps a tag renamed while the reload was reading tags', async () => {
    const a = tag('a', 'old');
    const renamed = tag('a', 'new');
    const { result } = await setup([a]);
    const { held, reload } = await reloadWithHeldTagsRead(result, [renamed]);

    act(() => { result.current.setTags((prev) => prev.map((t) => (t.id === 'a' ? renamed : t))); });
    await act(async () => {
      held.resolve([a]);
      await reload;
    });

    expect(names(result.current.tags)).toEqual(['new']);
  });

  it('keeps a tag deleted while the reload was reading tags', async () => {
    const a = tag('a');
    const gone = tag('gone');
    const { result } = await setup([a, gone]);
    const { held, reload } = await reloadWithHeldTagsRead(result, [a]);

    act(() => { result.current.setTags((prev) => prev.filter((t) => t.id !== 'gone')); });
    await act(async () => {
      held.resolve([a, gone]);
      await reload;
    });

    expect(names(result.current.tags)).toEqual(['a']);
  });

  // Codex review of #379: the first read lost to the write and was dropped, so the
  // list held only the new tag until some later refresh.
  it('keeps every tag when one is created during the first tags read', async () => {
    const a = tag('a');
    const b = tag('b');
    const created = tag('created');
    const firstRead = deferred<Tag[]>();
    vi.mocked(fetchTagsOffline).mockReturnValueOnce(firstRead.promise).mockResolvedValue([a, b, created]);
    const { result } = renderHook(() => useNotesSync({
      userId: 'faded-count-user', keys: KEYS, isHydrating: false,
      openNoteIdRef: FIRST_READ_REF, onOpenNoteRemoved: FIRST_READ_ON_REMOVED,
    }));
    await waitFor(() => expect(vi.mocked(fetchTagsOffline)).toHaveBeenCalled());

    act(() => { result.current.setTags((prev) => [...prev, created]); });
    await act(async () => { firstRead.resolve([a, b]); });

    await waitFor(() => expect(names(result.current.tags)).toEqual(['a', 'b', 'created']));
  });

  // Where it should not fire.
  it('applies the tags read when no tag changed during it', async () => {
    const a = tag('a');
    const pulled = tag('pulled');
    const { result } = await setup([a]);
    const { held, reload } = await reloadWithHeldTagsRead(result, [a, pulled]);

    await act(async () => {
      held.resolve([a, pulled]);
      await reload;
    });

    expect(names(result.current.tags)).toEqual(['a', 'pulled']);
  });

  it('does not let a note write during the read block the tags read', async () => {
    const a = tag('a');
    const pulled = tag('pulled');
    const { result } = await setup([a]);
    const { held, reload } = await reloadWithHeldTagsRead(result, [a]);

    act(() => { result.current.setNotes((prev) => [...prev]); });
    await act(async () => {
      held.resolve([a, pulled]);
      await reload;
    });

    expect(names(result.current.tags)).toEqual(['a', 'pulled']);
  });
});
