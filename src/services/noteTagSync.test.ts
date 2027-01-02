import 'fake-indexeddb/auto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { waitFor } from '@testing-library/react';
import { getOfflineDb, type LocalNote } from '../lib/offlineDb';
import { reconcileNoteTags, subscribeToNoteTags } from './noteTagSync';
import { supabase } from '../lib/supabase';
import { describeRefusedSocket, REFUSED_SOCKET } from '../test/realtimeFailureCases';

const transport = vi.hoisted(() => {
  const t = { rows: [] as { note_id: string; tag_id: string }[], handlers: [] as ((event: unknown) => void)[], fail: false, channel: () => {
    const c = { on: (_event: string, _filter: unknown, handler: (event: unknown) => void) => { t.handlers.push(handler); return c; }, subscribe: (ready: (status: string) => void) => { ready('SUBSCRIBED'); return c; } };
    return c;
  } };
  return t;
});
vi.mock('../lib/supabase', () => { const supabase = {
  from: () => {
    let id: string | undefined;
    const q = { select: () => q, order: () => q, eq: (_: string, value: string) => { id = value; return q; },
      range: (from: number, to: number) => Promise.resolve({ data: transport.rows.filter(row => !id || row.note_id === id).slice(from, to + 1), error: transport.fail ? new Error('Disconnected') : null }) };
    return q;
  },
  channel: vi.fn(transport.channel), removeChannel: vi.fn(),
}; return { supabase, ownTable: supabase.from }; });
vi.mock('../lib/offlineDb', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../lib/offlineDb')>();
  // Each simulated browser owns its own database connection.
  const stores = new Map<string, InstanceType<typeof actual.YidhanDB>>();
  return { ...actual, getOfflineDb: (id: string) => {
    if (!stores.has(id)) stores.set(id, new actual.YidhanDB(id));
    return stores.get(id)!;
  } };
});
const clients = ['tag-client-a', 'tag-client-b'];
afterEach(async () => {
  for (const id of clients) { const db = getOfflineDb(id); await db.notes.clear(); await db.noteTags.clear(); await db.syncQueue.clear(); }
  transport.rows = []; transport.handlers = []; transport.fail = false;
});
async function seed() {
  for (const id of clients) await getOfflineDb(id).notes.put({ id: 'shared-note', userId: id } as LocalNote);
}
it('makes an added tag visible in two isolated client stores without changing the note or signing in again', async () => {
  await seed();
  const changedA = vi.fn(), changedB = vi.fn();
  const ready = vi.fn();
  const stopA = subscribeToNoteTags(clients[0], changedA, ready), stopB = subscribeToNoteTags(clients[1], changedB, ready);
  expect(ready).toHaveBeenCalledTimes(2);
  expect(changedA).not.toHaveBeenCalled();
  const start = Date.now();
  transport.rows.push({ note_id: 'shared-note', tag_id: 'journal' });
  for (const handler of transport.handlers) handler({ new: transport.rows[0], old: {} });
  await waitFor(() => { expect(changedA).toHaveBeenCalled(); expect(changedB).toHaveBeenCalled(); }, { timeout: 5000 });
  for (const id of clients) expect(await getOfflineDb(id).noteTags.get(['shared-note', 'journal'])).toBeDefined();
  expect(Date.now() - start).toBeLessThan(5000);
  expect(ready).toHaveBeenCalledTimes(2); // Targeted events do not trigger another full catch-up.
  stopA(); stopB();
});
it('retains local queued removals and never deletes links from a failed listing', async () => {
  await seed();
  const db = getOfflineDb(clients[0]);
  await db.noteTags.put({ noteId: 'shared-note', tagId: 'old', syncStatus: 'synced', lastSyncedAt: 1 });
  transport.fail = true;
  await expect(reconcileNoteTags(clients[0])).rejects.toThrow();
  expect(await db.noteTags.count()).toBe(1);
  transport.fail = false;
  await db.syncQueue.add({ clientMutationId: 'remove', operation: 'remove_tag', entityType: 'noteTag', entityId: 'shared-note:journal', payload: {}, createdAt: 1, retryCount: 0 });
  transport.rows = [{ note_id: 'shared-note', tag_id: 'journal' }];
  await reconcileNoteTags(clients[0]);
  expect(await db.noteTags.count()).toBe(0);
});
it('writes a link once and leaves it alone on later cycles, but still writes one it does not hold', async () => {
  await seed();
  const db = getOfflineDb(clients[0]);
  transport.rows = [{ note_id: 'shared-note', tag_id: 'journal' }, { note_id: 'shared-note', tag_id: 'poetry' }];

  // First cycle: neither link is held locally, so both are written.
  const firstPass = vi.spyOn(db.noteTags, 'put');
  expect(await reconcileNoteTags(clients[0])).toBe(2);
  expect(firstPass).toHaveBeenCalledTimes(2);
  firstPass.mockRestore();

  // Second cycle over identical server rows: nothing has changed, so the
  // scan still runs but performs no writes. This is the regression the
  // gate exists for — it used to rewrite every row, every pull, forever.
  const secondPass = vi.spyOn(db.noteTags, 'put');
  expect(await reconcileNoteTags(clients[0])).toBe(0);
  expect(secondPass).not.toHaveBeenCalled();

  // A genuinely new link on a later cycle is still written, so the gate
  // suppresses redundant writes rather than all of them.
  transport.rows.push({ note_id: 'shared-note', tag_id: 'letters' });
  expect(await reconcileNoteTags(clients[0])).toBe(1);
  expect(secondPass).toHaveBeenCalledTimes(1);
  expect(secondPass).toHaveBeenCalledWith(expect.objectContaining({ tagId: 'letters' }));
  secondPass.mockRestore();

  expect(await db.noteTags.count()).toBe(3);
});
it('leaves the stored link untouched when the server repeats a row it already holds', async () => {
  await seed();
  const db = getOfflineDb(clients[0]);
  // A synced link whose lastSyncedAt is deliberately ancient. Nothing reads
  // the field for noteTags, so a reconcile must neither refresh nor clear it.
  await db.noteTags.put({ noteId: 'shared-note', tagId: 'journal', syncStatus: 'synced', lastSyncedAt: 1 });
  transport.rows = [{ note_id: 'shared-note', tag_id: 'journal' }];

  expect(await reconcileNoteTags(clients[0])).toBe(0);

  const stored = await db.noteTags.get(['shared-note', 'journal']);
  expect(stored).toEqual({ noteId: 'shared-note', tagId: 'journal', syncStatus: 'synced', lastSyncedAt: 1 });
});

it('repairs a sent link an older version left pending, so a later removal reaches it', async () => {
  await seed();
  const db = getOfflineDb(clients[0]);
  await db.noteTags.put({ noteId: 'shared-note', tagId: 'journal', syncStatus: 'pending', lastSyncedAt: null });
  await db.noteTags.put({ noteId: 'shared-note', tagId: 'unsent', syncStatus: 'pending', lastSyncedAt: null });
  transport.rows = [{ note_id: 'shared-note', tag_id: 'journal' }];
  await reconcileNoteTags(clients[0]);
  expect(await db.noteTags.get(['shared-note', 'journal'])).toMatchObject({ syncStatus: 'synced' });

  await new Promise((resolve) => setTimeout(resolve, 2));
  transport.rows = [];
  await reconcileNoteTags(clients[0]);
  expect((await db.noteTags.toArray()).map((link) => link.tagId)).toEqual(['unsent']);
});

it('keeps links for known notes and drops unknown ones without calling db.notes.toArray()', async () => {
  await seed();
  const db = getOfflineDb(clients[0]);
  transport.rows = [
    { note_id: 'shared-note', tag_id: 'journal' },
    { note_id: 'missing-note', tag_id: 'orphan' },
  ];

  const toArraySpy = vi.spyOn(db.notes, 'toArray');
  const getSpy = vi.spyOn(db.notes, 'get');
  try {
    expect(await reconcileNoteTags(clients[0])).toBe(1);
    expect(toArraySpy).not.toHaveBeenCalled();
    expect(await db.noteTags.get(['shared-note', 'journal'])).toBeDefined();
    expect(await db.noteTags.get(['missing-note', 'orphan'])).toBeUndefined();

    // Targeted reconcile also checks existence by key without reading the note payload.
    transport.rows.push({ note_id: 'shared-note', tag_id: 'letters' });
    expect(await reconcileNoteTags(clients[0], 'shared-note')).toBe(1);
    expect(await reconcileNoteTags(clients[0], 'missing-note')).toBe(0);
    expect(toArraySpy).not.toHaveBeenCalled();
    expect(getSpy).not.toHaveBeenCalled();
    expect(await db.noteTags.get(['shared-note', 'letters'])).toBeDefined();
    expect(await db.noteTags.get(['missing-note', 'orphan'])).toBeUndefined();
  } finally {
    toArraySpy.mockRestore();
    getSpy.mockRestore();
  }
});

describe('subscribeToNoteTags when the realtime socket cannot open', () => {
  const client = vi.mocked(supabase) as unknown as Parameters<typeof describeRefusedSocket>[0];
  let warn: ReturnType<typeof vi.spyOn>;
  beforeEach(() => { warn = vi.spyOn(console, 'warn').mockImplementation(() => {}); });
  afterEach(() => { warn.mockRestore(); client.channel.mockImplementation(transport.channel); client.removeChannel.mockReset(); });

  // useNotesSync runs a catch-up pull on ready. A socket that never opens never
  // says ready, so the failure stands in for it: the pull still runs, once.
  // Like a real ready, it comes later, never inside the subscribe call.
  const refused = () => ({ on() { return this; }, subscribe() { throw REFUSED_SOCKET; } });

  it('calls onReady once, after the call returns, when subscribe() throws, and never onChange', async () => {
    client.channel.mockImplementationOnce(refused);
    const onChange = vi.fn(), onReady = vi.fn();
    const stop = subscribeToNoteTags(clients[0], onChange, onReady);
    expect(onReady).not.toHaveBeenCalled();
    await Promise.resolve();
    expect(onReady).toHaveBeenCalledTimes(1);
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(onReady).toHaveBeenCalledTimes(1);
    expect(onChange).not.toHaveBeenCalled();
    expect(() => stop()).not.toThrow();
  });

  it('calls onReady once when supabase.channel() throws', async () => {
    client.channel.mockImplementationOnce(() => { throw REFUSED_SOCKET; });
    const onReady = vi.fn();
    const stop = subscribeToNoteTags(clients[0], vi.fn(), onReady);
    await Promise.resolve();
    expect(onReady).toHaveBeenCalledTimes(1);
    expect(() => stop()).not.toThrow();
  });

  // React StrictMode mounts, stops and mounts again in one go. The first
  // mount's fallback must not start a sync of its own.
  it('never calls onReady when stopped before the fallback runs', async () => {
    client.channel.mockImplementationOnce(refused);
    const onReady = vi.fn();
    subscribeToNoteTags(clients[0], vi.fn(), onReady)();
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(onReady).not.toHaveBeenCalled();
  });

  it('catches and warns when onReady throws after a failed subscribe', async () => {
    client.channel.mockImplementationOnce(refused);
    const broken = new Error('ready handler broke');
    const onReady = vi.fn(() => { throw broken; });
    expect(() => subscribeToNoteTags(clients[0], vi.fn(), onReady)).not.toThrow();
    await Promise.resolve();
    expect(onReady).toHaveBeenCalledTimes(1);
    expect(warn).toHaveBeenCalledWith(expect.any(String), broken);
  });

  it('calls onReady only on SUBSCRIBED when the socket opens', () => {
    let report: (status: string) => void = () => {};
    client.channel.mockImplementationOnce(() => ({ on() { return this; }, subscribe(cb: (status: string) => void) { report = cb; return this; } }));
    const onReady = vi.fn();
    const stop = subscribeToNoteTags(clients[0], vi.fn(), onReady);
    expect(onReady).not.toHaveBeenCalled();
    report('CHANNEL_ERROR');
    expect(onReady).not.toHaveBeenCalled();
    report('SUBSCRIBED');
    expect(onReady).toHaveBeenCalledTimes(1);
    stop();
    expect(warn).not.toHaveBeenCalled();
  });

  describeRefusedSocket(client, () => subscribeToNoteTags(clients[0], vi.fn(), vi.fn()), transport.channel);
});
