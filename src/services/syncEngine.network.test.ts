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

vi.mock('../lib/supabase', async (importOriginal) => {
  vi.stubEnv('VITE_SUPABASE_URL', 'http://supabase.test');
  vi.stubEnv('VITE_SUPABASE_ANON_KEY', 'anon');
  vi.stubGlobal('fetch', (...args: Parameters<typeof fetch>) => net.fetch(...args));
  return await importOriginal();
});

import { clearSyncState, fullSync, processQueue, pullRemoteChanges, setConflictHandler } from './syncEngine';
import {
  addTagToNoteOffline,
  fetchNotesOffline,
  hydrateFromServer,
  needsHydration,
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
import { supabase } from '../lib/supabase';
import { isClientOutdated, resetClientVersionForTests } from './schemaVersion';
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

const SESSION_KEY = 'sb-supabase-auth-token';
const jwt = (claims: Row) => `h.${btoa(JSON.stringify(claims))}.s`;
/** Store a session the way the auth client does. A negative life is an expired one. */
const signIn = (userId = USER, life = 3600) => localStorage.setItem(SESSION_KEY, JSON.stringify({
  access_token: jwt({ sub: userId, role: 'authenticated', life }), refresh_token: `refresh-${userId}`,
  token_type: 'bearer', expires_in: life, expires_at: Math.floor(Date.now() / 1000) + life, user: { id: userId },
}));
/** The account a request was made as, or null for the anon key. */
const askedAs = (init?: RequestInit): string | null => {
  const token = new Headers(init?.headers).get('Authorization')?.replace('Bearer ', '') ?? '';
  try { return JSON.parse(atob(token.split('.')[1])).sub ?? null; } catch { return null; }
};

let notes: Map<string, Row>;
let tags: Map<string, Row>;
/** What the auth server answers to a refresh. */
let refresh: Reply;
let links: Set<string>;
let requests: string[];
/** The time each listing of `notes` asked for newer rows than, or null for all of them. */
let askedSince: (string | null)[];
let clock = 0;
/** Return a reply to fail this request, or null to let the server answer. */
let fail: (method: string, table: string) => Reply | null;
let minWebVersion: number;

/** The database trigger's `updated_at`. */
const stamp = () => new Date(Date.parse('2026-11-02T00:00:00Z') + ++clock * 1000).toISOString();

/** Postgres compares microseconds, which `Date` drops. */
const micros = (time: string) => Date.parse(time) * 1000 + Number(/\.\d{3}(\d{3})/.exec(time)?.[1] ?? 0);

/** Enough of PostgREST for the notes, tags and note_tags calls the engine makes. */
const server = async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
  const url = new URL(String(input));
  const method = init?.method ?? 'GET';
  const table = url.pathname.split('/').pop() ?? '';
  requests.push(`${method} ${table}`);
  // The database's CORS rules would refuse a header it does not know.
  if (new Headers(init?.headers).has('x-yidhan-owner')) throw new Error('The owner header was sent');
  const failure = fail(method, table);
  if (failure) return failure();
  if (table === 'token') return refresh();

  // Row level security: another caller sees and changes no row, and gets no error.
  if (askedAs(init) !== USER) {
    if (method === 'GET') return json([]);
    if (method === 'POST') return refused();
    return method === 'PATCH'
      ? json({ code: 'PGRST116', details: 'The result contains 0 rows' }, 406) : new Response(null, { status: 204 });
  }

  const eq = (column: string) => url.searchParams.get(column)?.replace(/^eq\./, '');
  const body = init?.body ? JSON.parse(String(init.body)) as Row : {};

  if (table === 'schema_version') {
    return json({ min_web_version: minWebVersion });
  }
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
  if (table === 'tags' && method === 'GET') {
    const since = eq('updated_at')?.replace(/^gt\./, '');
    return json([...tags.values()].filter((row) => !eq('id') || row.id === eq('id'))
      .filter((row) => !since || micros(String(row.updated_at)) > micros(since)));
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
  resetClientVersionForTests();
  minWebVersion = 1;
  notes = new Map();
  tags = new Map();
  signIn();
  refresh = () => json({ code: 'refresh_token_not_found', message: 'Invalid Refresh Token' }, 400);
  links = new Set();
  requests = [];
  askedSince = [];
  fail = () => null;
  net.fetch = server;
  await Promise.all([db().notes.clear(), db().tags.clear(), db().noteTags.clear(), db().syncQueue.clear(), db().conflicts.clear(), db().meta.clear()]);
  vi.spyOn(console, 'error').mockImplementation(() => {});
  vi.spyOn(console, 'warn').mockImplementation(() => {});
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

describe('a sync without its user\'s session', () => {
  const ids = async (table: 'notes' | 'tags') => (await db()[table].toArray()).map((row) => row.id).sort();
  const linked = async () => (await db().noteTags.toArray()).map((link) => `${link.noteId}:${link.tagId}`);
  const local = async () => ({
    notes: await db().notes.toArray(), tags: await db().tags.toArray(), links: await db().noteTags.toArray(),
    marks: (await db().meta.toArray()).filter((row) => row.key.startsWith('pull:')),
  });
  const signOut = () => localStorage.removeItem(SESSION_KEY);
  const addTag = (id: string) =>
    tags.set(id, { id, name: id, color: 'sage', created_at: '2026-11-01T00:00:00Z', updated_at: stamp() });
  /** Run `change` just before the server answers request number `at`. */
  const before = (at: number, change: () => void) => {
    const from = requests.length;
    fail = () => { if (requests.length - from === at) change(); return null; };
  };

  beforeEach(async () => {
    notes.set('o', buildServerNoteRow('o', encryptedServerFields('o')));
    addTag('t');
    links.add('n:t');
    await hydrateFromServer(USER);
    await fullSync(USER);
  });

  const ENDS: [string, () => void][] = [
    ['has ended', signOut],
    ['cannot be refreshed', () => signIn(USER, -60)],
    ['belongs to another account', () => signIn('somebody-else')],
  ];

  it.each(ENDS)('changes nothing when the session %s before it starts', async (_name, end) => {
    const held = await local();
    end();
    const result = await fullSync(USER);
    expect(await local()).toEqual(held);
    expect(result.deleted).toEqual({ notes: 0, tags: 0 });
    expect(result.pullErrors.length).toBeGreaterThan(0);
  });

  it('changes nothing when a refresh fails for a passing reason and the session stays', async () => {
    const held = await local();
    vi.spyOn(supabase.auth, 'getSession').mockResolvedValue({ data: { session: null }, error: null });
    await fullSync(USER);
    expect(await local()).toEqual(held);
    expect((await fetchNotesOffline(USER)).map((note) => note.id).sort()).toEqual(['n', 'o']);
  });

  it.each(ENDS)('loses nothing when the session %s after any one request', async (_name, end) => {
    const from = requests.length;
    await fullSync(USER);
    const count = requests.length - from;
    expect(count).toBeGreaterThan(4);
    const held = await local();
    for (let at = 1; at <= count; at++) {
      signIn();
      before(at, end);
      await fullSync(USER);
      expect(await local(), `after request ${at}`).toEqual(held);
    }
  });

  it('gets a change made meanwhile once the user is back', async () => {
    signOut();
    Object.assign(notes.get('o')!, encryptedServerFields('o2'), { updated_at: stamp() });
    await fullSync(USER);
    signIn();
    await fullSync(USER);
    expect((await db().notes.get('o'))?.contentHash).toBe('hash-o2');
    expect(await ids('notes')).toEqual(['n', 'o']);
  });

  it.each(ENDS)('does not take a first download as complete when the session %s', async (_name, end) => {
    const held = await local();
    await db().meta.clear();
    end();
    await expect(hydrateFromServer(USER)).rejects.toThrow();
    expect(await local()).toEqual({ ...held, marks: [] });
    signIn();
    expect(await needsHydration(USER)).toBe(true);
  });

  it.each([1, 2])('does not take a first download as complete when the session ends after request %i', async (at) => {
    const held = await local();
    await db().meta.clear();
    before(at, signOut);
    await expect(hydrateFromServer(USER)).rejects.toThrow();
    expect(await local()).toEqual({ ...held, marks: [] });
  });

  it.each<[string, () => Promise<unknown>]>([
    ['a delete', () => permanentDeleteNoteOffline(USER, 'n')],
    ['a fade', () => softDeleteNoteOffline(USER, 'n')],
    ['a pin', () => toggleNotePinOffline(USER, 'n', true)],
    ['a new note', () => queueSyncOperation(USER, 'create', 'note', 'x', { pinned: false, ...encryptedServerFields('x') })],
    ['an edit', () => queueSyncOperation(USER, 'update', 'note', 'n', encryptedServerFields('n2'))],
    ['a deleted tag', () => deleteTagOffline(USER, 't')],
    ['a renamed tag', () => queueSyncOperation(USER, 'update', 'tag', 't', { name: 'new', color: 'sage' })],
    ['a removed link', () => removeTagFromNoteOffline(USER, 'n', 't')],
    ['an added link', () => addTagToNoteOffline(USER, 'o', 't')],
  ])('keeps %s waiting, however often it is tried, and sends nothing', async (_name, change) => {
    await change();
    const waiting = await queue();
    const held = await local();
    signOut();
    requests = [];
    for (let i = 0; i < 6; i++) await processQueue(USER);
    expect(await queue()).toMatchObject(waiting.map((entry) => ({ id: entry.id, status: 'pending', retryCount: 0 })));
    expect((await local()).notes.map((note) => note.id)).toEqual(held.notes.map((note) => note.id));
    expect((await local()).tags).toEqual(held.tags);
    expect(requests).toEqual([]);
  });

  it('goes on with a token refreshed in the middle', async () => {
    notes.set('p', buildServerNoteRow('p', { ...encryptedServerFields('p'), updated_at: stamp() }));
    notes.delete('o');
    refresh = () => { signIn(); return json(JSON.parse(localStorage.getItem(SESSION_KEY)!)); };
    before(1, () => signIn(USER, -60));
    const result = await fullSync(USER);
    expect(requests).toContain('POST token');
    expect(result.pullErrors).toEqual([]);
    expect(await ids('notes')).toEqual(['n', 'p']);
  });

  it('empties the library when the account really is empty', async () => {
    notes.clear();
    tags.clear();
    links.clear();
    await new Promise((resolve) => setTimeout(resolve, 2));
    await fullSync(USER);
    expect([await ids('notes'), await ids('tags'), await linked()]).toEqual([[], [], []]);
  });

  it('takes a first download of an empty account as complete', async () => {
    notes.clear();
    tags.clear();
    links.clear();
    await db().meta.clear();
    await hydrateFromServer(USER);
    expect(await needsHydration(USER)).toBe(false);
    expect(await ids('notes')).toEqual([]);
  });
});

describe('a library that lost rows the server still has', () => {
  const ids = async (table: 'notes' | 'tags') => (await db()[table].toArray()).map((row) => row.id).sort();
  const fullReads = () => askedSince.filter((since) => since === null).length;

  beforeEach(async () => {
    for (const id of ['o', 'p']) notes.set(id, buildServerNoteRow(id, { ...encryptedServerFields(id), updated_at: stamp() }));
    for (const id of ['t', 'u']) {
      tags.set(id, { id, name: id, color: 'sage', created_at: '2026-11-01T00:00:00Z', updated_at: stamp() });
    }
    links.add('n:t');
    await hydrateFromServer(USER);
    askedSince = [];
  });

  /** What an empty answer once did: every synced row went, and the marks and hydration record stayed. */
  const wipe = () => Promise.all([db().notes.clear(), db().tags.clear(), db().noteTags.clear()]);

  it('gets them all back in the next sync, then reads only newer ones again', async () => {
    await wipe();
    Object.assign(notes.get('o')!, encryptedServerFields('o2'), { updated_at: stamp() });
    expect(await needsHydration(USER)).toBe(false);
    expect(await fullSync(USER)).toMatchObject({ pulled: { notes: 3 }, pullErrors: [] });
    expect([await ids('notes'), await ids('tags')]).toEqual([['n', 'o', 'p'], ['t', 'u']]);
    expect(await db().noteTags.count()).toBe(1);
    expect(fullReads()).toBe(1);

    await fullSync(USER);
    expect(fullReads()).toBe(1);
  });

  it('gets them back while changes wait, and keeps those changes', async () => {
    await wipe();
    const mine = { ...buildSyncedLocalNote('o', { lastSyncedAt: 1 }), userId: USER, syncStatus: 'pending' as const, contentHash: 'mine' };
    await db().notes.put(mine);
    await queueSyncOperation(USER, 'update', 'note', 'o', { ...encryptedServerFields('o'), content_hash: 'mine' });
    await db().syncQueue.toCollection().modify({ status: 'blocked' });
    await fullSync(USER);
    expect(await ids('notes')).toEqual(['n', 'o', 'p']);
    expect((await db().notes.get('o'))?.contentHash).toBe('mine');
    expect(await queue()).toHaveLength(1);
  });

  it('tries again when that read fails', async () => {
    await wipe();
    let reads = 0;
    fail = (method, table) => (method === 'GET' && table === 'notes' && ++reads === 3 ? unavailable : null);
    expect((await fullSync(USER)).pullErrors).toHaveLength(1);
    fail = () => null;
    await fullSync(USER);
    expect(await ids('notes')).toEqual(['n', 'o', 'p']);
  });

  it('does not read everything again for a note or tag deleted here whose delete waits', async () => {
    await permanentDeleteNoteOffline(USER, 'n');
    await deleteTagOffline(USER, 't');
    await pullRemoteChanges(USER);
    expect(fullReads()).toBe(0);
    expect(requests.filter((request) => request === 'GET tags')).toHaveLength(3);
    expect([await ids('notes'), await ids('tags')]).toEqual([['o', 'p'], ['u']]);
  });

  it('does not read everything again for notes deleted on another device', async () => {
    notes.delete('p');
    await fullSync(USER);
    expect(fullReads()).toBe(0);
    expect(await ids('notes')).toEqual(['n', 'o']);
  });
});

it('does not take an answer with no list in it as an empty library', async () => {
  fail = (method) => (method === 'GET' ? () => new Response(null, { status: 404 }) : null);
  await fullSync(USER);
  await expect(hydrateFromServer(USER)).rejects.toThrow();
  expect(await db().notes.count()).toBe(1);
});

describe('minimum client version gate', () => {
  it('pauses queue sends without blocking entries while still pulling remote changes', async () => {
    minWebVersion = 2;
    await toggleNotePinOffline(USER, 'n', true);
    notes.set('remote-new', buildServerNoteRow('remote-new', { ...encryptedServerFields('remote-new'), updated_at: stamp() }));

    const result = await fullSync(USER);

    expect(isClientOutdated()).toBe(true);
    expect(result.processed).toBe(0);
    expect(result.blocked).toBe(0);
    expect(result.pulled.notes).toBe(1);
    expect(await db().notes.get('remote-new')).toBeDefined();
    expect(notes.get('n')?.pinned).toBe(false);
    expect(await queue()).toMatchObject([{ status: 'pending', retryCount: 0 }]);
    expect(requests.filter((r) => r.startsWith('PATCH') || r.startsWith('POST') || r.startsWith('DELETE'))).toEqual([]);
  });

  it('catches a floor raised mid-session and resumes draining when lowered again', async () => {
    await toggleNotePinOffline(USER, 'n', true);
    expect((await processQueue(USER)).processed).toBe(1);
    expect(notes.get('n')?.pinned).toBe(true);

    // Server raises floor while app is open.
    minWebVersion = 2;
    await toggleNotePinOffline(USER, 'n', false);
    expect((await processQueue(USER)).processed).toBe(0);
    expect(notes.get('n')?.pinned).toBe(true);
    expect(await queue()).toMatchObject([{ status: 'pending', retryCount: 0 }]);

    // Server lowers floor again -> next sync drains queued edits without losing them.
    minWebVersion = 1;
    expect((await processQueue(USER)).processed).toBe(1);
    expect(notes.get('n')?.pinned).toBe(false);
    expect(await queue()).toEqual([]);
    expect(isClientOutdated()).toBe(false);
  });

  it('does not auto-block old pending edits while outdated', async () => {
    minWebVersion = 2;
    await toggleNotePinOffline(USER, 'n', true);
    await processQueue(USER);
    expect(isClientOutdated()).toBe(true);

    const twoDaysAgo = Date.now() - 48 * 60 * 60 * 1000;
    await db().syncQueue.toCollection().modify({ createdAt: twoDaysAgo, retryCount: 4 });

    const result = await processQueue(USER);
    expect(result.blocked).toBe(0);
    expect(await queue()).toMatchObject([{ status: 'pending' }]);
  });

  it('carries on when min_web_version column is missing (42703)', async () => {
    fail = (method, table) =>
      method === 'GET' && table === 'schema_version'
        ? () => json({ code: '42703', message: 'column schema_version.min_web_version does not exist' }, 400)
        : null;
    await toggleNotePinOffline(USER, 'n', true);

    const result = await processQueue(USER);
    expect(result.processed).toBe(1);
    expect(notes.get('n')?.pinned).toBe(true);
    expect(isClientOutdated()).toBe(false);
  });
});

describe('push-only local saves vs full sync remote requests', () => {
  it('pushes a local note pin without running any pull or membership queries', async () => {
    // Establish initial pull marks.
    await fullSync(USER);

    // Baseline (before): fullSync on a local pin runs 5 pull/membership queries + schema check + PATCH = 7 requests.
    requests.length = 0;
    await toggleNotePinOffline(USER, 'n', true);
    await fullSync(USER);
    expect(requests).toEqual([
      'GET notes',
      'GET notes',
      'GET tags',
      'GET tags',
      'GET note_tags',
      'GET schema_version',
      'PATCH notes',
    ]);

    // Push-only (after): processQueue runs only schema check + PATCH write = 2 requests, 0 pull queries.
    requests.length = 0;
    await toggleNotePinOffline(USER, 'n', false);
    const pushResult = await processQueue(USER);
    expect(pushResult.processed).toBe(1);
    expect(requests).toEqual(['GET schema_version', 'PATCH notes']);
  });

  it('pushes a local note content update with zero pull queries', async () => {
    // Establish initial pull marks.
    await fullSync(USER);

    const updatePayload = {
      title: '',
      content: '',
      pinned: false,
      deleted_at: null,
      ...encryptedServerFields('n-v2'),
    };

    // Baseline (before): fullSync runs 5 pull queries + schema check + conflict-check GET + PATCH = 8 requests.
    requests.length = 0;
    await queueSyncOperation(USER, 'update', 'note', 'n', updatePayload);
    await fullSync(USER);
    expect(requests).toEqual([
      'GET notes',
      'GET notes',
      'GET tags',
      'GET tags',
      'GET note_tags',
      'GET schema_version',
      'GET notes',
      'PATCH notes',
    ]);

    // Push-only (after): processQueue runs only schema check + conflict-check GET + PATCH = 3 requests, 0 pull queries.
    requests.length = 0;
    await queueSyncOperation(USER, 'update', 'note', 'n', {
      ...updatePayload,
      ...encryptedServerFields('n-v3'),
    });
    const pushResult = await processQueue(USER);
    expect(pushResult.processed).toBe(1);
    expect(requests).toEqual(['GET schema_version', 'GET notes', 'PATCH notes']);
  });
});
