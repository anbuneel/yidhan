/**
 * A change made here asks for a sync soon after, and only then.
 *
 * The hooks are wired as App wires them, over the real offline store and the real
 * useNotesSync and useSyncEngine. Only sign-in, the network status and the sync run itself
 * are fake, so each test counts the syncs that would really have started.
 */
import 'fake-indexeddb/auto';
import { useRef, type ReactElement } from 'react';
import { act, cleanup, fireEvent, render, renderHook, screen } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { getOfflineDb } from '../lib/offlineDb';
import type { DerivedKeys } from '../lib/encryption';
import { seedOfflineNote } from '../test/seedOfflineNote';
import type { Note } from '../types';

const USER = 'local-changes-user';
const state = vi.hoisted(() => ({
  user: null as { id: string } | null,
  isOnline: true,
  listed: [] as unknown[],
  fullSync: vi.fn(),
  processQueue: vi.fn(),
  updateEncryptedNote: vi.fn(),
}));
const toast = vi.hoisted(() => Object.assign(vi.fn(), { success: vi.fn(), error: vi.fn(), dismiss: vi.fn() }));

vi.mock('react-hot-toast', () => ({ default: toast }));
vi.mock('../contexts/authState', async (original) => ({
  ...(await original<typeof import('../contexts/authState')>()),
  useAuth: () => ({ user: state.user, isHydrating: false }),
}));
const onReconnect = vi.hoisted(() => () => () => {});
vi.mock('./useNetworkStatus', () => ({
  useNetworkStatus: () => ({ isOnline: state.isOnline, onReconnect }),
}));
vi.mock('../services/syncEngine', async (original) => ({
  ...(await original<typeof import('../services/syncEngine')>()),
  fullSync: state.fullSync,
  processQueue: state.processQueue,
}));
vi.mock('../services/encryptedNotes', () => ({
  fetchDecryptedNotes: async () => state.listed,
  decryptNoteFromServer: vi.fn(),
  updateEncryptedNote: state.updateEncryptedNote,
  createEncryptedNote: vi.fn(),
}));
vi.mock('../services/notes', () => ({
  cleanupExpiredFadedNotes: async () => 0,
  subscribeToNotes: () => () => {},
}));
vi.mock('../services/tags', () => ({ subscribeToTags: () => () => {} }));
vi.mock('../services/noteTagSync', () => ({ subscribeToNoteTags: () => () => {} }));
vi.mock('./useStoragePersistence', () => ({ useStoragePersistence: () => {} }));

import { useNotesSync } from './useNotesSync';
import { useNoteActions } from './useNoteActions';
import { useTagActions } from './useTagActions';

const db = () => getOfflineDb(USER);
const KEYS = {} as DerivedKeys;
const NOTHING_PUSHED = {
  processed: 0, failed: 0, blocked: 0, conflicts: 0, errors: [],
};
const NOTHING_SYNCED = {
  ...NOTHING_PUSHED,
  pulled: { notes: 0, tags: 0 }, deleted: { notes: 0, tags: 0 }, pullErrors: [],
};
/** Past the 2-second wait, and well short of the 60-second interval. */
const SOON = 2100;

const openNoteIdRef = { current: null };
const onOpenNoteRemoved = () => {};

function useApp() {
  const userId = state.user?.id;
  const keys = userId ? KEYS : null;
  const sync = useNotesSync({ userId, keys, isHydrating: false, openNoteIdRef, onOpenNoteRemoved });
  const notesRef = useRef(sync.notes);
  notesRef.current = sync.notes;
  const actions = useNoteActions({
    userId, keys, notes: sync.notes, notesRef, setNotes: sync.setNotes,
    refreshFadedNotesCount: sync.refreshFadedNotesCount, openNoteIdRef, onOpenNoteClosed: () => {},
    triggerCoalescedSync: sync.triggerCoalescedSync, applyOptimistic: sync.applyOptimistic,
  });
  const tagActions = useTagActions({
    userId, notes: sync.notes, tags: sync.tags, setNotes: sync.setNotes,
    setTags: sync.setTags, setSelectedTagIds: sync.setSelectedTagIds,
    triggerCoalescedSync: sync.triggerCoalescedSync,
  });
  return { sync, actions, tagActions };
}

const pass = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms); });
const queued = async () => (await db().syncQueue.toArray()).map((entry) => entry.operation);

/** The app, open and settled: its own first sync is over and not counted. */
async function open(titles: string[]) {
  const notes: Note[] = [];
  for (const title of titles) notes.push(await seedOfflineNote(USER, title));
  await db().syncQueue.clear();
  state.listed = notes;
  const app = renderHook(() => useApp());
  await pass(5000);
  // Startup initial sync must remain a full sync, not a push-only run.
  expect(state.fullSync).toHaveBeenCalledOnce();
  expect(state.processQueue).not.toHaveBeenCalled();
  state.fullSync.mockClear();
  state.processQueue.mockClear();
  return { ...app, ids: notes.map((note) => note.id), notes };
}
type AppHook = Awaited<ReturnType<typeof open>>;

const fade = (app: AppHook, id: string) => act(() => app.result.current.actions.handleNoteDelete(id));

/** Sign-out, or a connection lost or found, as the app sees it. */
async function change(app: AppHook, to: Partial<Pick<typeof state, 'user' | 'isOnline'>>) {
  Object.assign(state, to);
  await act(async () => { app.rerender(); });
}

function showUndo() {
  const toastCall = toast.mock.calls.at(-1) as unknown as [(t: { id: string }) => ReactElement];
  render(toastCall[0]({ id: 'toast' }));
}
const clickUndo = () => act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Undo' })); });
/** Undo writes to IndexedDB, which runs on real time. */
const undoWritten = () => vi.waitFor(() => expect(toast.success).toHaveBeenCalledWith('Note restored'));

beforeEach(async () => {
  vi.clearAllMocks();
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'setInterval', 'clearInterval'] });
  Object.assign(state, { user: { id: USER }, isOnline: true, listed: [] });
  state.fullSync.mockResolvedValue(NOTHING_SYNCED);
  state.processQueue.mockResolvedValue(NOTHING_PUSHED);
  state.updateEncryptedNote.mockImplementation(async (_userId: string, id: string, title: string, content: string) => ({
    id, userId: USER, title, content, pinned: false, tags: [], deletedAt: null,
    createdAt: new Date(), updatedAt: new Date(), syncStatus: 'pending' as const, contentHash: 'h-next',
  }));
  await Promise.all([db().notes.clear(), db().tags.clear(), db().noteTags.clear(), db().syncQueue.clear()]);
});
afterEach(() => {
  cleanup();
  vi.useRealTimers();
  vi.restoreAllMocks();
});

describe('a note save', () => {
  it('pushes once soon after without pulling remote state', async () => {
    const app = await open(['a']);
    const note = app.notes[0];
    await act(() => app.result.current.actions.handleNoteUpdate({ ...note, content: '<p>edited</p>' }));
    expect(state.processQueue).not.toHaveBeenCalled();
    expect(state.fullSync).not.toHaveBeenCalled();
    await pass(SOON);
    expect(state.processQueue).toHaveBeenCalledExactlyOnceWith(USER);
    expect(state.fullSync).not.toHaveBeenCalled();
  });

  it('coalesces rapid saves into one push without calling fullSync', async () => {
    const app = await open(['a']);
    const note = app.notes[0];
    await act(() => app.result.current.actions.handleNoteUpdate({ ...note, content: '<p>v1</p>' }));
    await pass(500);
    await act(() => app.result.current.actions.handleNoteUpdate({ ...note, content: '<p>v2</p>' }));
    await pass(10_000);
    expect(state.processQueue).toHaveBeenCalledOnce();
    expect(state.fullSync).not.toHaveBeenCalled();
  });
});

describe('a fade', () => {
  it('starts one push soon after without calling fullSync', async () => {
    const app = await open(['a']);
    await fade(app, app.ids[0]);
    expect(await queued()).toEqual(['soft_delete']);
    expect(state.processQueue).not.toHaveBeenCalled();
    expect(state.fullSync).not.toHaveBeenCalled();
    await pass(SOON);
    expect(state.processQueue).toHaveBeenCalledExactlyOnceWith(USER);
    expect(state.fullSync).not.toHaveBeenCalled();
  });

  it('starts one push for several in a row', async () => {
    const app = await open(['a', 'b', 'c']);
    for (const id of app.ids) {
      await fade(app, id);
      await pass(500);
    }
    expect(state.processQueue).not.toHaveBeenCalled();
    await pass(10_000);
    expect(state.processQueue).toHaveBeenCalledOnce();
    expect(state.fullSync).not.toHaveBeenCalled();
  });

  it('starts none when it fails', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const app = await open(['a']);
    expect(await fade(app, 'not-here')).toBe(false);
    await pass(SOON);
    expect(state.processQueue).not.toHaveBeenCalled();
    expect(state.fullSync).not.toHaveBeenCalled();
  });

  it('starts none offline, and stays queued', async () => {
    const app = await open(['a']);
    await change(app, { isOnline: false });
    await fade(app, app.ids[0]);
    await pass(10_000);
    expect(state.processQueue).not.toHaveBeenCalled();
    expect(state.fullSync).not.toHaveBeenCalled();
    expect(await queued()).toEqual(['soft_delete']);
  });

  it('starts none when the connection goes before the wait is over', async () => {
    const app = await open(['a']);
    await fade(app, app.ids[0]);
    await change(app, { isOnline: false });
    await pass(10_000);
    expect(state.processQueue).not.toHaveBeenCalled();
    expect(state.fullSync).not.toHaveBeenCalled();
  });

  it('starts none signed out', async () => {
    const app = await open(['a']);
    await change(app, { user: null });
    expect(await fade(app, app.ids[0])).toBe(false);
    await pass(10_000);
    expect(state.processQueue).not.toHaveBeenCalled();
    expect(state.fullSync).not.toHaveBeenCalled();
  });

  it('starts none when the reader signs out before the wait is over', async () => {
    const app = await open(['a']);
    await fade(app, app.ids[0]);
    await change(app, { user: null });
    await pass(10_000);
    expect(state.processQueue).not.toHaveBeenCalled();
    expect(state.fullSync).not.toHaveBeenCalled();
  });
});

describe('Undo on a fade', () => {
  it('starts one push of its own after the fade has been sent', async () => {
    const app = await open(['a']);
    await fade(app, app.ids[0]);
    await pass(SOON);
    state.processQueue.mockClear();
    showUndo();
    await clickUndo();
    await undoWritten();
    await pass(SOON);
    expect(state.processQueue).toHaveBeenCalledOnce();
    expect(state.fullSync).not.toHaveBeenCalled();
  });

  it('shares one push with a fade that has not been sent', async () => {
    const app = await open(['a']);
    await fade(app, app.ids[0]);
    showUndo();
    await clickUndo();
    await undoWritten();
    await pass(10_000);
    expect(state.processQueue).toHaveBeenCalledOnce();
    expect(state.fullSync).not.toHaveBeenCalled();
  });

  it('starts one push when the note was faded offline and the connection is back', async () => {
    const app = await open(['a']);
    await change(app, { isOnline: false });
    await fade(app, app.ids[0]);
    showUndo();
    await change(app, { isOnline: true });
    await pass(3000); // The full sync a reconnect starts.
    state.fullSync.mockClear();
    state.processQueue.mockClear();
    await clickUndo();
    await undoWritten();
    await pass(SOON);
    expect(state.processQueue).toHaveBeenCalledOnce();
    expect(state.fullSync).not.toHaveBeenCalled();
  });

  it('starts none when it fails', async () => {
    const app = await open(['a']);
    await fade(app, app.ids[0]);
    await pass(SOON);
    state.processQueue.mockClear();
    showUndo();
    await db().notes.clear();
    await clickUndo();
    await vi.waitFor(() => expect(toast.error).toHaveBeenCalled());
    await pass(SOON);
    expect(state.processQueue).not.toHaveBeenCalled();
    expect(state.fullSync).not.toHaveBeenCalled();
  });

  it('starts none after a sign-out', async () => {
    const app = await open(['a']);
    await fade(app, app.ids[0]);
    showUndo();
    await change(app, { user: null });
    await clickUndo();
    await undoWritten();
    await pass(10_000);
    expect(state.processQueue).not.toHaveBeenCalled();
    expect(state.fullSync).not.toHaveBeenCalled();
  });
});

describe('a pin', () => {
  it('starts one push without calling fullSync, also when changed back at once', async () => {
    const app = await open(['a']);
    await act(() => app.result.current.actions.handleTogglePin(app.ids[0], true));
    await act(() => app.result.current.actions.handleTogglePin(app.ids[0], false));
    await pass(10_000);
    expect(state.processQueue).toHaveBeenCalledOnce();
    expect(state.fullSync).not.toHaveBeenCalled();
  });

  it('starts none when it fails', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const app = await open(['a']);
    await act(() => app.result.current.actions.handleTogglePin('not-here', true));
    await pass(SOON);
    expect(state.processQueue).not.toHaveBeenCalled();
    expect(state.fullSync).not.toHaveBeenCalled();
  });
});

describe('tag edits', () => {
  it('starts one push when creating a tag and toggling it on a note, without calling fullSync', async () => {
    const app = await open(['a']);
    await act(() => app.result.current.tagActions.handleSaveTag('work', 'sage'));
    const createdTag = app.result.current.sync.tags[0];
    expect(createdTag).toBeDefined();
    await act(() => app.result.current.tagActions.handleNoteTagToggle(app.ids[0], createdTag.id));
    await pass(SOON);
    expect(state.processQueue).toHaveBeenCalledExactlyOnceWith(USER);
    expect(state.fullSync).not.toHaveBeenCalled();
  });
});

describe('manual refresh', () => {
  it('still runs fullSync and not push-only', async () => {
    const app = await open(['a']);
    await act(() => app.result.current.sync.triggerSync());
    expect(state.fullSync).toHaveBeenCalledExactlyOnceWith(USER);
    expect(state.processQueue).not.toHaveBeenCalled();
  });
});
