/**
 * What the save label says after live updates.
 *
 * The encryption, the offline store, `toNote`, the sync engine and useNotesSync are the real
 * ones. Only the Supabase client is fake, and a test delivers its live updates when it likes.
 */
import 'fake-indexeddb/auto';
import { act, renderHook, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const USER = 'u';
vi.mock('../lib/supabase', async () => (await import('../test/fakeNotesServer')).fakeSupabase());
vi.mock('../services/notes', async (original) => ({
  ...(await original<typeof import('../services/notes')>()),
  cleanupExpiredFadedNotes: async () => 0,
}));
vi.mock('../contexts/authState', async (original) => ({
  ...(await original<typeof import('../contexts/authState')>()),
  useAuth: () => ({ user: { id: 'u' }, isHydrating: false }),
}));
const onReconnect = vi.hoisted(() => () => () => {});
vi.mock('./useNetworkStatus', () => ({ useNetworkStatus: () => ({ isOnline: true, onReconnect }) }));
// One fake channel holds the note handlers, so nothing else may subscribe to it.
vi.mock('../services/tags', () => ({ subscribeToTags: () => () => {} }));
vi.mock('../services/noteTagSync', () => ({
  subscribeToNoteTags: () => () => {}, reconcileNoteTags: async () => 0, markNoteTagSynced: async () => {},
}));
vi.mock('./useStoragePersistence', () => ({ useStoragePersistence: () => {} }));

import { useNotesSync } from './useNotesSync';
import { createEncryptedNote, updateEncryptedNote } from '../services/encryptedNotes';
import { clearSyncState, fullSync } from '../services/syncEngine';
import { encryptNote, importAesKey, importHmacKey, type DerivedKeys } from '../lib/encryption';
import { getOfflineDb } from '../lib/offlineDb';
import { events, serverUpdate, srv, table, type RealtimeEvent } from '../test/fakeNotesServer';
import { getSaveLabel } from '../utils/saveStatus';

const db = getOfflineDb(USER);
const openNoteIdRef = { current: null };
const onOpenNoteRemoved = () => {};
let keys: DerivedKeys;
let id: string;

const tick = () => new Promise((resolve) => setTimeout(resolve, 3));

function mount() {
  return renderHook(() => useNotesSync({ userId: USER, keys, isHydrating: false, openNoteIdRef, onOpenNoteRemoved }));
}
type App = ReturnType<typeof mount>;

const listed = (app: App) => app.result.current.notes.find((note) => note.id === id)!;

/** The label over `words`, as Editor asks for it once they are saved here. */
function label(app: App, words: string) {
  const note = listed(app);
  return getSaveLabel({
    localSaved: true, synced: note.syncStatus === 'synced', matchesDraft: note.content === words,
    hash: note.contentHash, confirmedHash: note.confirmedContentHash,
  });
}

/** Delivers live updates and waits until the store and the screen are done with them. */
async function deliver(list: RealtimeEvent[] = events.splice(0)) {
  await act(async () => {
    for (const [event, row] of list) srv.handlers[event]({ new: row, old: row });
    await new Promise((resolve) => setTimeout(resolve, 50));
  });
}

/** Saves words, and shows them in the list as the app does. */
async function save(app: App, words: string) {
  await tick();
  const saved = await updateEncryptedNote(USER, id, 't', words, keys);
  act(() => app.result.current.setNotes((notes) => notes.map((note) => (note.id === id ? saved : note))));
}

/** Sends what waits, and reads the list on screen again, as the app does after a sync. */
async function sync(app: App) {
  await act(async () => {
    await app.result.current.triggerSync();
    await app.result.current.refreshFromSync();
  });
}

async function otherDeviceWrites(words: string) {
  const e = await encryptNote(id, USER, 't', words, keys);
  serverUpdate(id, { encrypted_payload: e.ciphertext, encryption_iv: e.iv, encryption_version: e.version, content_hash: e.contentHash });
}

beforeEach(async () => {
  Object.defineProperty(navigator, 'onLine', { value: true, configurable: true });
  vi.spyOn(console, 'log').mockImplementation(() => {});
  table.clear();
  events.length = 0;
  Object.assign(srv, { last: 0, skew: 0, loseNextReply: false });
  await Promise.all([db.notes.clear(), db.syncQueue.clear(), db.conflicts.clear(), db.meta.clear()]);
  clearSyncState();
  const aes = crypto.getRandomValues(new Uint8Array(32));
  const hmac = crypto.getRandomValues(new Uint8Array(32));
  keys = {
    encryptionKey: await importAesKey(aes), hashKey: await importHmacKey(hmac),
    salt: new Uint8Array(16), rawEncryptionKey: aes, rawHashKey: hmac,
  };
  id = (await createEncryptedNote(USER, 't', '<p>base</p>', keys)).id;
  await fullSync(USER);
  events.length = 0;
});
afterEach(() => {
  vi.restoreAllMocks();
});

/** The app, open on the one synced note, and quiet. */
async function open() {
  const app = mount();
  await waitFor(() => expect(app.result.current.loading).toBe(false));
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, 100)); });
  expect(label(app, '<p>base</p>')).toBe('Synced');
  return app;
}

describe('the save label and live updates', () => {
  it('stays "Synced" when the echo of the save comes after the sync', async () => {
    const app = await open();
    await save(app, '<p>mine</p>');
    expect(label(app, '<p>mine</p>')).toBe('Saved here');
    await sync(app);
    await waitFor(() => expect(label(app, '<p>mine</p>')).toBe('Synced'));

    expect(events).toHaveLength(1);
    await deliver();
    expect(label(app, '<p>mine</p>')).toBe('Synced');
  });

  it('stays "Saved here" when an echo of the save before comes over words not sent yet', async () => {
    const app = await open();
    await save(app, '<p>first</p>');
    await sync(app);
    await save(app, '<p>second</p>');
    await deliver();
    expect(listed(app).content).toBe('<p>second</p>');
    expect(label(app, '<p>second</p>')).toBe('Saved here');
  });

  it('does not say "Synced" over the draft when the live update holds other words', async () => {
    const app = await open();
    await save(app, '<p>mine</p>');
    await sync(app);
    await tick();
    events.length = 0;
    await otherDeviceWrites('<p>theirs</p>');
    await deliver();
    expect(listed(app).content).toBe('<p>theirs</p>');
    expect(label(app, '<p>mine</p>')).toBe('Saved here');
  });

  it('does not say "Synced" for words saved while a live update is being decrypted', async () => {
    const app = await open();
    await otherDeviceWrites('<p>theirs</p>');
    const decrypt = crypto.subtle.decrypt.bind(crypto.subtle);
    let release = () => {};
    const held = new Promise<void>((resolve) => { release = resolve; });
    const spy = vi.spyOn(crypto.subtle, 'decrypt').mockImplementationOnce(async (...args) => {
      await held;
      return decrypt(...args);
    });
    await deliver();
    expect(spy).toHaveBeenCalled();
    await save(app, '<p>mine</p>');
    expect(label(app, '<p>mine</p>')).toBe('Saved here');
    await act(async () => { release(); await new Promise((resolve) => setTimeout(resolve, 50)); });
    for (const words of ['<p>mine</p>', '<p>theirs</p>']) expect(label(app, words)).toBe('Saved here');
  });
});
