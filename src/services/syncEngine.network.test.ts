/**
 * syncEngine: what a failed request does to a queued change.
 *
 * The real supabase client runs here over a fake `fetch`. postgrest-js never rejects: it
 * resolves with a plain-object error and puts the HTTP status on the response, 0 for a
 * request that never got an answer. The module mocks the other syncEngine files use
 * cannot show a mistake about that shape, so these tests do not use them.
 */
import 'fake-indexeddb/auto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

type Row = Record<string, unknown>;
type Reply = () => Response | Promise<Response>;

const net = vi.hoisted(() => ({ fetch: null as unknown as typeof fetch }));

vi.mock('@capacitor/core', () => ({ Capacitor: { isNativePlatform: () => false } }));
vi.mock('../lib/supabase', async (importOriginal) => {
  vi.stubEnv('VITE_SUPABASE_URL', 'http://supabase.test');
  vi.stubEnv('VITE_SUPABASE_ANON_KEY', 'anon');
  vi.stubGlobal('fetch', (...args: Parameters<typeof fetch>) => net.fetch(...args));
  return await importOriginal();
});

import { clearSyncState, fullSync, processQueue, pullRemoteChanges, setConflictHandler } from './syncEngine';
import {
  addTagToNoteOffline,
  permanentDeleteNoteOffline,
  queueSyncOperation,
  removeTagFromNoteOffline,
  restoreNoteOffline,
  retryBlockedSyncEntries,
  softDeleteNoteOffline,
  toggleNotePinOffline,
  upsertNoteFromServer,
} from './offlineNotes';
import { deleteTagOffline } from './offlineTags';
import { reconcileNoteTags } from './noteTagSync';
import { getOfflineDb } from '../lib/offlineDb';
import { buildServerNoteRow, buildSyncedLocalNote, encryptedServerFields } from '../test/syncEngineTestKit';

const USER = 'network-test-user';
const db = () => getOfflineDb(USER);
const queue = () => db().syncQueue.toArray();

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });
const dropped: Reply = () => Promise.reject(new TypeError('Failed to fetch'));
const unavailable: Reply = () => json({ message: 'unavailable' }, 503);
const refused: Reply = () =>
  json({ code: '42501', message: 'new row violates row-level security policy' }, 403);

let notes: Map<string, Row>;
let links: Set<string>;
let requests: string[];
/** The time each listing of `notes` asked for newer rows than, or null for all of them. */
let askedSince: (string | null)[];
let clock = 0;
/** Return a reply to fail this request, or null to let the server answer. */
let fail: (method: string, table: string) => Reply | null;

/** The database trigger's `updated_at`. */
const stamp = () => new Date(Date.parse('2026-11-02T00:00:00Z') + ++clock * 1000).toISOString();

/** Enough of PostgREST for the notes, tags and note_tags calls the engine makes. */
const server = async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
  const url = new URL(String(input));
  const method = init?.method ?? 'GET';
  const table = url.pathname.split('/').pop() ?? '';
  requests.push(`${method} ${table}`);
  const failure = fail(method, table);
  if (failure) return failure();

  const eq = (column: string) => url.searchParams.get(column)?.replace(/^eq\./, '');
  const body = init?.body ? JSON.parse(String(init.body)) as Row : {};

  if (table === 'note_tags') {
    if (method === 'POST') {
      if (!notes.has(String(body.note_id))) return json({ code: '23503', message: 'violates foreign key constraint' }, 409);
      links.add(`${body.note_id}:${body.tag_id}`);
      return new Response(null, { status: 201 });
    }
    if (method === 'DELETE') {
      links.delete(`${eq('note_id')}:${eq('tag_id')}`);
      return new Response(null, { status: 204 });
    }
    return json([...links].map((link) => ({ note_id: link.split(':')[0], tag_id: link.split(':')[1] })));
  }
  if (table !== 'notes') return method === 'GET' ? json([]) : new Response(null, { status: 204 });

  const matches = [...notes.values()].filter((row) =>
    ['id', 'updated_at'].every((column) => !eq(column) || eq(column)!.startsWith('gt.') || row[column] === eq(column))
  );
  if (method === 'GET') {
    if (url.searchParams.get('select') !== '*' || eq('id')) return json(matches);
    const since = url.searchParams.get('updated_at')?.replace(/^gt\./, '') ?? null;
    askedSince.push(since);
    return json([...notes.values()].filter((row) => !since || Date.parse(String(row.updated_at)) > Date.parse(since)));
  }
  if (method === 'POST') {
    if (notes.has(String(body.id))) return json({ code: '23505', message: 'duplicate key value' }, 409);
    const row = { ...body, updated_at: stamp() };
    notes.set(String(body.id), row);
    return json(row, 201);
  }
  if (method === 'PATCH') {
    for (const row of matches) Object.assign(row, body, { updated_at: stamp() });
    return matches.length ? json(matches[0]) : json({ code: 'PGRST116', details: 'The result contains 0 rows' }, 406);
  }
  for (const row of matches) notes.delete(String(row.id));
  return new Response(null, { status: 204 });
};

beforeEach(async () => {
  clearSyncState();
  notes = new Map();
  links = new Set();
  requests = [];
  askedSince = [];
  fail = () => null;
  net.fetch = server;
  await Promise.all([db().notes.clear(), db().tags.clear(), db().noteTags.clear(), db().syncQueue.clear(), db().conflicts.clear(), db().meta.clear()]);
  vi.spyOn(console, 'error').mockImplementation(() => {});
  vi.spyOn(console, 'log').mockImplementation(() => {});
  notes.set('n', buildServerNoteRow('n', encryptedServerFields('n')));
  await db().notes.put({
    ...buildSyncedLocalNote('n'), userId: USER, syncStatus: 'synced', confirmedContentHash: 'hash-n',
  });
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe('a request that fails for a passing reason', () => {
  it.each<[string, Reply]>([
    ['a dropped connection', dropped],
    ['a 503', unavailable],
    ['a 502 with an HTML body', () => new Response('<html>Bad gateway</html>', { status: 502 })],
    ['a 429', () => json({ message: 'slow down' }, 429)],
  ])('stays pending after %s, and the next sync sends it', async (_name, reply) => {
    await toggleNotePinOffline(USER, 'n', true);
    fail = () => reply;
    expect(await processQueue(USER)).toMatchObject({ processed: 0, failed: 1, blocked: 0 });
    expect(await queue()).toMatchObject([{ status: 'pending' }]);

    fail = () => null;
    expect(await processQueue(USER)).toMatchObject({ processed: 1, blocked: 0 });
    expect(notes.get('n')?.pinned).toBe(true);
    expect(await queue()).toEqual([]);
  });

  it('never blocks a change however often the connection drops', async () => {
    await toggleNotePinOffline(USER, 'n', true);
    fail = () => dropped;
    for (let i = 0; i < 7; i++) await processQueue(USER);
    expect(await queue()).toMatchObject([{ status: 'pending', retryCount: 0, lastError: 'TypeError: Failed to fetch' }]);
  });

  it('still blocks after five answers of 503', async () => {
    await toggleNotePinOffline(USER, 'n', true);
    fail = () => unavailable;
    for (let i = 0; i < 4; i++) await processQueue(USER);
    expect(await queue()).toMatchObject([{ status: 'pending', retryCount: 4 }]);
    expect(await processQueue(USER)).toMatchObject({ blocked: 1 });
    expect(await queue()).toMatchObject([{ status: 'blocked', lastError: 'unavailable' }]);
  });
});

describe('a request the server refuses', () => {
  it('blocks at once and keeps the code and message', async () => {
    await toggleNotePinOffline(USER, 'n', true);
    fail = () => refused;
    expect(await processQueue(USER)).toMatchObject({ blocked: 1, failed: 0 });
    expect(await queue()).toMatchObject([
      { status: 'blocked', lastError: '[42501] new row violates row-level security policy' },
    ]);
  });
});

describe('a failed check for a row that may exist', () => {
  // The create landed earlier and its reply was lost.
  beforeEach(async () => {
    notes.set('c', buildServerNoteRow('c', encryptedServerFields('c')));
    await db().notes.put({ ...buildSyncedLocalNote('c', { lastSyncedAt: null }), userId: USER });
    await queueSyncOperation(USER, 'create', 'note', 'c', { pinned: false, ...encryptedServerFields('c') });
  });

  it('recognises a note that is already there', async () => {
    expect(await processQueue(USER)).toMatchObject({ processed: 1, blocked: 0 });
    expect(requests).not.toContain('POST notes');
  });

  it('does not insert the note again', async () => {
    fail = (method) => (method === 'GET' ? unavailable : null);
    await processQueue(USER);
    expect(requests).not.toContain('POST notes');
    expect(await queue()).toMatchObject([{ status: 'pending' }]);
  });
});

it('does not insert a tag again when the check for it fails', async () => {
  await queueSyncOperation(USER, 'create', 'tag', 't', { name: 'x', color: 'sage' });
  fail = (method, table) => (method === 'GET' && table === 'tags' ? unavailable : null);
  await processQueue(USER);
  expect(requests).not.toContain('POST tags');
  expect(await queue()).toMatchObject([{ status: 'pending' }]);
});

it('does not rebuild a note when the read-back after a zero-row write fails', async () => {
  await toggleNotePinOffline(USER, 'n', true);
  fail = (method) => {
    if (method === 'PATCH') return () => json({ code: 'PGRST116', details: 'The result contains 0 rows' }, 406);
    return method === 'GET' ? unavailable : null;
  };
  await processQueue(USER);
  expect(requests).not.toContain('POST notes');
  expect(await queue()).toMatchObject([{ status: 'pending' }]);
});

describe('Retry after a later change replaced the blocked one', () => {
  /** Block the queued change, make a newer one, sync it, then press Retry. */
  async function blockThen(later: () => Promise<void>) {
    fail = (method) => (method === 'GET' ? null : refused);
    await processQueue(USER);
    expect(await queue()).toMatchObject([{ status: 'blocked' }]);
    fail = () => null;
    await later();
    await processQueue(USER);
    await retryBlockedSyncEntries(USER);
    await processQueue(USER);
    expect(await queue()).toEqual([]);
  }

  it('leaves a restored note restored', async () => {
    await softDeleteNoteOffline(USER, 'n');
    await blockThen(() => restoreNoteOffline(USER, 'n'));
    expect(notes.get('n')?.deleted_at).toBeNull();
  });

  it('keeps the last pin choice', async () => {
    await toggleNotePinOffline(USER, 'n', true);
    await blockThen(() => toggleNotePinOffline(USER, 'n', false));
    expect(notes.get('n')?.pinned).toBe(false);
  });

  it('leaves a removed tag removed', async () => {
    await addTagToNoteOffline(USER, 'n', 't');
    await blockThen(() => removeTagFromNoteOffline(USER, 'n', 't'));
    expect(links).toEqual(new Set());
  });

  it('leaves a re-added tag in place', async () => {
    links.add('n:t');
    await db().noteTags.put({ noteId: 'n', tagId: 't', syncStatus: 'synced', lastSyncedAt: 1 });
    await removeTagFromNoteOffline(USER, 'n', 't');
    await blockThen(() => addTagToNoteOffline(USER, 'n', 't'));
    expect(links).toEqual(new Set(['n:t']));
  });
});

describe('Retry on a blocked change nothing replaced', () => {
  it('sends it', async () => {
    await softDeleteNoteOffline(USER, 'n');
    fail = (method) => (method === 'GET' ? null : refused);
    await processQueue(USER);
    fail = () => null;
    // A different kind of change does not replace the fade.
    await toggleNotePinOffline(USER, 'n', true);
    expect(await retryBlockedSyncEntries(USER)).toBe(1);
    await processQueue(USER);
    expect(notes.get('n')).toMatchObject({ pinned: true, deleted_at: expect.any(String) });
  });
});

describe('changes blocked by an earlier version of the app', () => {
  it('Retry drops a fade the note no longer shows, and sends the rest', async () => {
    // An older version left the fade behind when the restore was queued.
    await queueSyncOperation(USER, 'soft_delete', 'note', 'n', { deletedAt: '2026-11-01T00:00:00.000Z' });
    await queueSyncOperation(USER, 'pin', 'note', 'n', { pinned: true });
    await db().notes.update('n', { pinned: true });
    await db().syncQueue.toCollection().modify({ status: 'blocked' });
    await retryBlockedSyncEntries(USER);
    await processQueue(USER);
    expect(notes.get('n')).toMatchObject({ pinned: true, deleted_at: null });
    expect(await queue()).toEqual([]);
  });

  it('Retry clears a tag change whose note is gone', async () => {
    await queueSyncOperation(USER, 'add_tag', 'noteTag', 'gone:t', { noteId: 'gone', tagId: 't' });
    await db().syncQueue.toCollection().modify({ status: 'blocked' });
    await retryBlockedSyncEntries(USER);
    expect(await queue()).toEqual([]);
  });

  it('Retry never drops a blocked create, even with no local record', async () => {
    await queueSyncOperation(USER, 'create', 'note', 'x', { pinned: false, ...encryptedServerFields('x') });
    await db().syncQueue.toCollection().modify({ status: 'blocked' });
    await retryBlockedSyncEntries(USER);
    expect(await queue()).toMatchObject([{ operation: 'create', status: 'pending' }]);
  });
});

describe('deleting something just tagged', () => {
  beforeEach(async () => {
    await addTagToNoteOffline(USER, 'n', 't');
    await addTagToNoteOffline(USER, 'n', 'other');
    await queueSyncOperation(USER, 'add_tag', 'noteTag', 'n2:t', { noteId: 'n2', tagId: 't' });
  });
  const queued = async () => (await queue()).map((entry) => `${entry.operation} ${entry.entityId}`).sort();

  it('drops the tag changes of a permanently deleted note, and no others', async () => {
    await permanentDeleteNoteOffline(USER, 'n');
    expect(await queued()).toEqual(['add_tag n2:t', 'delete n']);
  });

  it('drops the note links of a deleted tag, and no others', async () => {
    await deleteTagOffline(USER, 't');
    expect(await queued()).toEqual(['add_tag n:other', 'delete t']);
  });
});

it('a full sync resends a change by itself once the connection is back', async () => {
  await toggleNotePinOffline(USER, 'n', true);
  fail = () => dropped;
  await fullSync(USER);
  fail = () => null;
  await fullSync(USER);
  expect(notes.get('n')?.pinned).toBe(true);
});

describe('a tag added here, then removed on another device', () => {
  const linked = async () => (await db().noteTags.toArray()).map((link) => link.tagId);

  it('goes away here too', async () => {
    await addTagToNoteOffline(USER, 'n', 't');
    await processQueue(USER);
    expect([...links]).toEqual(['n:t']);
    await new Promise((resolve) => setTimeout(resolve, 2));
    await reconcileNoteTags(USER);
    expect(await linked()).toEqual(['t']);

    links.clear();
    await new Promise((resolve) => setTimeout(resolve, 2));
    await reconcileNoteTags(USER);
    expect(await linked()).toEqual([]);
  });

  it('goes away when the server already had the link', async () => {
    await addTagToNoteOffline(USER, 'n', 't');
    fail = (method, table) => method === 'POST' && table === 'note_tags'
      ? () => json({ code: '23505', message: 'duplicate key value' }, 409) : null;
    await processQueue(USER);
    await new Promise((resolve) => setTimeout(resolve, 2));
    await reconcileNoteTags(USER);
    expect(await linked()).toEqual([]);
  });

  it('stays while the add has not been sent', async () => {
    await addTagToNoteOffline(USER, 'n', 't');
    fail = () => dropped;
    await processQueue(USER);
    fail = () => null;
    await reconcileNoteTags(USER);
    expect(await linked()).toEqual(['t']);
  });

  it('stays when the add is sent while an older listing is still loading', async () => {
    await addTagToNoteOffline(USER, 'n', 't');
    fail = (method, table) => method === 'GET' && table === 'note_tags'
      ? async () => { fail = () => null; await processQueue(USER); return json([]); } : null;
    await reconcileNoteTags(USER);
    expect([...links]).toEqual(['n:t']);
    expect(await linked()).toEqual(['t']);
  });

  it('keeps a tag taken off and put back while the first add was being sent', async () => {
    await addTagToNoteOffline(USER, 'n', 't');
    fail = (method, table) => method === 'POST' && table === 'note_tags'
      ? async () => {
        fail = () => null;
        await removeTagFromNoteOffline(USER, 'n', 't');
        await addTagToNoteOffline(USER, 'n', 't');
        return new Response(null, { status: 201 });
      } : null;
    await processQueue(USER);
    expect(await db().noteTags.toArray()).toMatchObject([{ tagId: 't', syncStatus: 'pending' }]);
    expect(await queue()).toMatchObject([{ operation: 'add_tag' }]);
  });
});

describe('the pull mark', () => {
  const words = async (id: string) => (await db().notes.get(id))?.contentHash;
  /** Another device writes a note, and this one hears nothing of it. */
  const otherDeviceWrites = (id: string, seed: string) =>
    Object.assign(notes.get(id)!, encryptedServerFields(seed), { updated_at: stamp() });
  const editHere = async (id: string, seed: string) => {
    const fields = encryptedServerFields(seed);
    await db().notes.update(id, {
      syncStatus: 'pending', encryptedPayload: fields.encrypted_payload, encryptionIv: fields.encryption_iv,
      contentHash: fields.content_hash, localUpdatedAt: Date.now(),
    });
    await queueSyncOperation(USER, 'update', 'note', id, fields);
  };

  beforeEach(async () => {
    notes.set('o', buildServerNoteRow('o', encryptedServerFields('o')));
    await db().notes.put({
      ...buildSyncedLocalNote('o'), userId: USER, syncStatus: 'synced', confirmedContentHash: 'hash-o',
    });
    await fullSync(USER);
    askedSince = [];
  });
  afterEach(() => setConflictHandler(null));

  it.each<[string, () => Promise<unknown>]>([
    ['an edit', () => editHere('n', 'n2')],
    ['a pin', () => toggleNotePinOffline(USER, 'n', true)],
    ['a new note', async () => {
      await db().notes.put({ ...buildSyncedLocalNote('new', { lastSyncedAt: null }), userId: USER });
      await queueSyncOperation(USER, 'create', 'note', 'new', { pinned: false, ...encryptedServerFields('new') });
    }],
  ])('is not moved by sending %s, so an earlier change from another device still arrives', async (_name, change) => {
    otherDeviceWrites('o', 'o2');
    await change();
    expect(await processQueue(USER)).toMatchObject({ processed: 1 });
    await pullRemoteChanges(USER);
    expect(await words('o')).toBe('hash-o2');
  });

  it('is not moved by a live change, so an earlier one that was missed still arrives', async () => {
    otherDeviceWrites('o', 'o2');
    const row = otherDeviceWrites('n', 'n2');
    await upsertNoteFromServer(USER, {
      id: 'n', title: '', content: '', tags: [], pinned: false, deletedAt: null,
      createdAt: new Date('2026-11-01T00:00:00Z'), updatedAt: new Date(String(row.updated_at)),
      serverUpdatedAt: new Date(String(row.updated_at)), encryptedPayload: 'ciphertext-n2', encryptionIv: 'iv-n2',
      encryptionVersion: 1, contentHash: 'hash-n2',
    });
    await pullRemoteChanges(USER);
    expect(await words('o')).toBe('hash-o2');
  });

  it('lets this device\'s own change come back with no conflict, no loop and nothing to reload', async () => {
    const conflict = vi.fn();
    setConflictHandler(conflict);
    await editHere('n', 'n2');
    await processQueue(USER);
    await fullSync(USER);
    const settled = await db().notes.toArray();
    const sent = requests.filter((request) => request.startsWith('PATCH')).length;

    for (let i = 0; i < 3; i++) expect(await fullSync(USER)).toMatchObject({ pulled: { notes: 0 }, conflicts: 0 });

    expect(conflict).not.toHaveBeenCalled();
    expect(await db().notes.toArray()).toEqual(settled);
    expect(await words('n')).toBe('hash-n2');
    expect(await queue()).toEqual([]);
    expect(requests.filter((request) => request.startsWith('PATCH'))).toHaveLength(sent);
    // Each pull asks from the row it read last, not from the start.
    expect(new Set(askedSince.slice(-3))).toEqual(new Set([String(notes.get('n')?.updated_at)]));
  });

  it('keeps words written here after the ones that come back', async () => {
    await editHere('n', 'n2');
    await processQueue(USER);
    fail = (method, table) => method === 'GET' && table === 'notes'
      ? async () => {
        fail = () => null;
        const row = { ...notes.get('n') };
        await editHere('n', 'n3');
        return json([row]);
      } : null;
    await pullRemoteChanges(USER);
    expect(await words('n')).toBe('hash-n3');
    await processQueue(USER);
    expect(notes.get('n')?.content_hash).toBe('hash-n3');
  });

  it('does not bring back a note deleted here for good while its delete waits', async () => {
    await editHere('n', 'n2');
    await processQueue(USER);
    await permanentDeleteNoteOffline(USER, 'n');
    await pullRemoteChanges(USER);
    expect(await db().notes.get('n')).toBeUndefined();
  });

  it('keeps a pin that waits, and still takes the words under it when the pin is dropped', async () => {
    fail = (method) => (method === 'GET' ? null : refused);
    await toggleNotePinOffline(USER, 'n', true);
    await processQueue(USER);
    otherDeviceWrites('n', 'n2');
    otherDeviceWrites('o', 'o2');
    await pullRemoteChanges(USER);
    expect(await db().notes.get('n')).toMatchObject({ pinned: true, contentHash: 'hash-n' });
    expect(await words('o')).toBe('hash-o2');

    // Retry drops a pin the note no longer shows, and nothing is sent for it.
    fail = () => null;
    await db().notes.update('n', { pinned: false });
    await retryBlockedSyncEntries(USER);
    await fullSync(USER);
    expect(await words('n')).toBe('hash-n2');
  });

  it('reads every note once on a device that has none yet, then only newer ones', async () => {
    await db().meta.clear();
    await fullSync(USER);
    await fullSync(USER);
    expect(askedSince).toEqual([null, expect.any(String)]);
  });
});

describe('an unencrypted row in a pull', () => {
  it('stops the pull: nothing is stored or deleted, and what waits here is still sent', async () => {
    await fullSync(USER);
    await db().notes.put({ ...buildSyncedLocalNote('gone'), userId: USER, syncStatus: 'synced', confirmedContentHash: 'hash-gone' });
    notes.set('a', buildServerNoteRow('a', { updated_at: stamp() }));
    notes.set('b', buildServerNoteRow('b', {
      updated_at: stamp(), title: 'Plain', encrypted_payload: null, encryption_iv: null, encryption_version: null, content_hash: null,
    }));
    links.add('n:t');
    await toggleNotePinOffline(USER, 'n', true);

    const result = await fullSync(USER);

    expect(result.pullErrors.map(({ error }) => error.message)).toEqual(['Refusing to store plaintext server note b']);
    expect(result).toMatchObject({ pulled: { notes: 0, tags: 0 }, deleted: { notes: 0, tags: 0 } });
    expect((await db().notes.toArray()).map((note) => note.id).sort()).toEqual(['gone', 'n']);
    expect(await db().noteTags.count()).toBe(0);
    expect(notes.get('n')?.pinned).toBe(true);

    // The mark did not move, so the good row arrives once the bad one is gone.
    notes.delete('b');
    await fullSync(USER);
    expect((await db().notes.toArray()).map((note) => note.id).sort()).toEqual(['a', 'n']);
  });
});
