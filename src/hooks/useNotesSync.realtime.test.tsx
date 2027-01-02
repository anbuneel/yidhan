// Dexie reads the IndexedDB globals once, when it loads, and that load is
// shared with later test files in the same worker. Load the fake first, as
// noteTagSync.test.ts does, so Dexie never caches a missing API.
import 'fake-indexeddb/auto';
import { Component, type ReactNode } from 'react';
import { renderHook, waitFor } from '@testing-library/react';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import type { DerivedKeys } from '../lib/encryption';
import type { Note } from '../types';

// The real notes, tags and note-tag services run here. Only the Supabase
// client under them is faked, with a realtime socket that Safari refuses.
const mocks = vi.hoisted(() => ({
  refuse: true,
  channels: [] as { subscribe: ReturnType<typeof vi.fn> }[],
  removeChannel: vi.fn(),
  triggerSync: vi.fn(),
  fetchDecryptedNotes: vi.fn(),
}));

vi.mock('../lib/supabase', () => ({
  supabase: {
    channel: () => {
      const c = {
        on: () => c,
        subscribe: vi.fn((cb?: (status: string) => void) => {
          if (mocks.refuse) throw new Error('WebSocket not available: The operation is insecure.');
          cb?.('SUBSCRIBED');
          return c;
        }),
      };
      mocks.channels.push(c);
      return c;
    },
    removeChannel: mocks.removeChannel,
  },
}));
vi.mock('../services/notes', async (importOriginal) => ({
  ...await importOriginal<typeof import('../services/notes')>(),
  cleanupExpiredFadedNotes: vi.fn().mockResolvedValue(0),
}));
vi.mock('../services/offlineNotes', () => ({
  countFadedNotesOffline: vi.fn().mockResolvedValue(0),
  upsertNoteFromServer: vi.fn(),
  deleteNoteFromServer: vi.fn(),
  upsertTagFromServer: vi.fn(),
  deleteTagFromServer: vi.fn(),
}));
vi.mock('../services/encryptedNotes', () => ({
  fetchDecryptedNotes: mocks.fetchDecryptedNotes,
  decryptNoteFromServer: vi.fn(),
}));
vi.mock('../services/offlineTags', () => ({ fetchTagsOffline: vi.fn().mockResolvedValue([]) }));
vi.mock('./useStoragePersistence', () => ({ useStoragePersistence: vi.fn() }));
vi.mock('./useSyncEngine', () => ({
  useSyncEngine: () => ({ conflicts: [], removeConflict: vi.fn(), triggerSync: mocks.triggerSync, triggerPush: vi.fn() }),
}));
vi.mock('../services/syncEngine', () => ({ invalidateSyncPullCursors: vi.fn(), reportConflict: vi.fn() }));
vi.mock('../utils/reliabilityTelemetry', () => ({ reportReliabilityIssue: vi.fn() }));

// The vmThreads pool runs several test files in one module cache and does
// not reset it between them. This file loads the real notes, tags and
// note-tag services, which other test files load under their own mocks. So
// it starts from a clean cache, imports the hook after that, and clears the
// cache again when done, so neither side gets the other's mocks.
let useNotesSync: typeof import('./useNotesSync').useNotesSync;
beforeAll(async () => {
  vi.resetModules();
  ({ useNotesSync } = await import('./useNotesSync'));
});
afterAll(() => {
  vi.resetModules();
});

const KEYS = {
  encryptionKey: {} as CryptoKey,
  hashKey: {} as CryptoKey,
  salt: new Uint8Array(16),
  rawEncryptionKey: new Uint8Array(32),
  rawHashKey: new Uint8Array(32),
} satisfies DerivedKeys;

const NOTE: Note = {
  id: 'kept', userId: 'realtime-user', title: 'Kept', content: '', pinned: false, tags: [],
  deletedAt: null, createdAt: new Date(), updatedAt: new Date(), syncStatus: 'synced',
};

const caught: unknown[] = [];
class Boundary extends Component<{ children: ReactNode }, { failed: boolean }> {
  state = { failed: false };
  static getDerivedStateFromError() { return { failed: true }; }
  componentDidCatch(error: unknown) { caught.push(error); }
  render() { return this.state.failed ? null : this.props.children; }
}

// Stable across renders, as App's are; a new ref each render re-runs the effects.
const openNoteIdRef = { current: null };
const onOpenNoteRemoved = vi.fn();

function mount(initialUserId: string | undefined = 'realtime-user') {
  return renderHook(({ userId }: { userId: string | undefined }) => useNotesSync({
    userId, keys: KEYS, isHydrating: false, openNoteIdRef, onOpenNoteRemoved,
  }), { initialProps: { userId: initialUserId }, wrapper: Boundary });
}

describe('useNotesSync when the realtime socket cannot open', () => {
  let warn: ReturnType<typeof vi.spyOn>;
  beforeEach(() => {
    caught.length = 0;
    mocks.refuse = true;
    mocks.channels.length = 0;
    mocks.removeChannel.mockReset().mockResolvedValue('ok');
    mocks.triggerSync.mockReset().mockResolvedValue({ outcome: 'success' });
    mocks.fetchDecryptedNotes.mockReset().mockResolvedValue([NOTE]);
    warn = vi.spyOn(console, 'warn').mockImplementation(() => {});
  });
  afterEach(() => warn.mockRestore());

  it('mounts, loads the notes, and never reaches the error boundary', async () => {
    const hook = mount();
    await waitFor(() => expect(hook.result.current.loading).toBe(false));
    expect(hook.result.current.notes.map((n) => n.id)).toEqual(['kept']);
    expect(caught).toEqual([]);
    // One warning for each of the three channels.
    expect(warn).toHaveBeenCalledTimes(3);
  });

  it('still runs the catch-up pull that a ready channel would have started', async () => {
    const hook = mount();
    await waitFor(() => expect(hook.result.current.loading).toBe(false));
    expect(mocks.triggerSync).toHaveBeenCalledTimes(1);
  });

  it('unmounts without throwing after a failed subscribe', async () => {
    const hook = mount();
    await waitFor(() => expect(hook.result.current.loading).toBe(false));
    expect(() => hook.unmount()).not.toThrow();
    expect(caught).toEqual([]);
  });

  it('subscribes again on a later mount once the socket can open', async () => {
    const first = mount();
    await waitFor(() => expect(first.result.current.loading).toBe(false));
    first.unmount();

    mocks.refuse = false;
    mocks.channels.length = 0;
    const second = mount();
    await waitFor(() => expect(second.result.current.loading).toBe(false));
    expect(mocks.channels).toHaveLength(3);
    for (const channel of mocks.channels) expect(channel.subscribe).toHaveBeenCalledTimes(1);
    expect(caught).toEqual([]);
  });

  it('subscribes again after sign-out and sign-in', async () => {
    const hook = mount();
    await waitFor(() => expect(hook.result.current.loading).toBe(false));
    hook.rerender({ userId: undefined });

    mocks.refuse = false;
    mocks.channels.length = 0;
    hook.rerender({ userId: 'realtime-user' });
    await waitFor(() => expect(mocks.channels).toHaveLength(3));
    for (const channel of mocks.channels) expect(channel.subscribe).toHaveBeenCalledTimes(1);
    expect(caught).toEqual([]);
  });
});
