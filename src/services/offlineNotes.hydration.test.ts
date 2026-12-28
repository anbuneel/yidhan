/**
 * Hydration: the first download on a new device, and any later one.
 *
 * The real `lib/supabase` runs here, paging helper included. Only the client under it
 * is fake: a server that, like Supabase, never returns more than 1,000 rows per request.
 */

import 'fake-indexeddb/auto';
import { afterAll, beforeEach, describe, expect, it, vi } from 'vitest';
import Dexie from 'dexie';

type Row = Record<string, unknown>;

const server = vi.hoisted(() => ({
  ROW_CAP: 1000,
  tables: {} as Record<string, Record<string, unknown>[]>,
  requests: [] as { table: string; from: number }[],
  /** Return an error to fail that request. */
  fail: null as null | ((table: string, from: number) => { message: string } | null),
  /** Runs once per request, before the rows are read. */
  onRequest: null as null | ((table: string, from: number) => void | Promise<void>),
}));

vi.mock('@supabase/supabase-js', () => {
  class Query {
    readonly headers = new Headers();
    private readonly keys: { column: string; ascending: boolean }[] = [];
    private from = 0;
    private to = Number.POSITIVE_INFINITY;
    private readonly table: string;

    constructor(table: string) {
      this.table = table;
    }
    select() {
      return this;
    }
    order(column: string, options?: { ascending?: boolean }) {
      this.keys.push({ column, ascending: options?.ascending ?? true });
      return this;
    }
    range(from: number, to: number) {
      this.from = from;
      this.to = to;
      return this;
    }
    private async run() {
      const { table, from } = this;
      server.requests.push({ table, from });
      await server.onRequest?.(table, from);
      const error = server.fail?.(table, from) ?? null;
      if (error) return { data: null, error };

      const rows = [...(server.tables[table] ?? [])];
      for (const { column } of this.keys) {
        if (rows.length > 0 && !(column in rows[0])) {
          return { data: null, error: { message: `column ${table}.${column} does not exist`, code: '42703' } };
        }
      }
      rows.sort((a, b) => {
        for (const { column, ascending } of this.keys) {
          const [x, y] = [String(a[column]), String(b[column])];
          if (x !== y) return (x < y ? -1 : 1) * (ascending ? 1 : -1);
        }
        return 0;
      });
      const end = Math.min(this.to + 1, from + server.ROW_CAP);
      return { data: rows.slice(from, end), error: null };
    }
    then<A, B>(
      resolve: (value: { data: Row[] | null; error: { message: string } | null }) => A,
      reject?: (reason: unknown) => B
    ) {
      return this.run().then(resolve, reject);
    }
  }

  return { createClient: () => ({ from: (table: string) => new Query(table) }) };
});

import { hydrateFromServer, needsHydration } from './offlineNotes';
import { readPullMark } from './pullMarks';
import { getOfflineDb, OFFLINE_CACHE_SCHEMA_VERSION, type LocalNote } from '../lib/offlineDb';
import { seedOfflineNote } from '../test/seedOfflineNote';

const USER = 'test-user-hydration';

// fake-indexeddb is slow with thousands of rows, and slower on a loaded CI runner.
vi.setConfig({ testTimeout: 90_000 });

const pad = (n: number) => String(n).padStart(5, '0');
const noteId = (n: number) => `note-${pad(n)}`;
const tagId = (n: number) => `tag-${pad(n)}`;

function serverNote(n: number): Row {
  // Newer ids are older notes, so "newest first" and "by id" disagree.
  const time = new Date(Date.UTC(2026, 0, 1) - n * 60_000).toISOString();
  return {
    id: noteId(n),
    user_id: USER,
    title: '',
    content: '',
    pinned: false,
    deleted_at: null,
    created_at: time,
    updated_at: time,
    display_updated_at: time,
    encrypted_payload: `ciphertext-${n}`,
    encryption_iv: `iv-${n}`,
    encryption_version: 1,
    content_hash: `hash-${n}`,
  };
}

function serverTag(n: number): Row {
  const time = new Date(Date.UTC(2026, 0, 1)).toISOString();
  return { id: tagId(n), user_id: USER, name: `tag ${n}`, color: 'stone', created_at: time, updated_at: time };
}

/** One link per note, and the notes share a few tags. */
function serverLink(n: number): Row {
  return { note_id: noteId(n), tag_id: tagId(n % 5) };
}

const many = (count: number, make: (n: number) => Row) => Array.from({ length: count }, (_, n) => make(n));

function localNote(id: string, overrides: Partial<LocalNote> = {}): LocalNote {
  const now = Date.now();
  return {
    id,
    userId: USER,
    title: '',
    content: '',
    pinned: false,
    deletedAt: null,
    createdAt: now,
    updatedAt: now,
    syncStatus: 'synced',
    lastSyncedAt: now,
    serverUpdatedAt: now,
    localUpdatedAt: now,
    encryptedPayload: `ciphertext-${id}`,
    encryptionIv: `iv-${id}`,
    encryptionVersion: 1,
    contentHash: `hash-${id}`,
    ...overrides,
  };
}

async function counts() {
  const db = getOfflineDb(USER);
  return { notes: await db.notes.count(), tags: await db.tags.count(), links: await db.noteTags.count() };
}

const hydrationStatus = async () => (await getOfflineDb(USER).meta.get('hydration'))?.status;

describe('hydrateFromServer', () => {
  beforeEach(async () => {
    const db = getOfflineDb(USER);
    await Promise.all([db.notes, db.tags, db.noteTags, db.syncQueue, db.meta, db.conflicts].map((t) => t.clear()));
    server.tables = { notes: [], tags: [], note_tags: [] };
    server.requests = [];
    server.fail = null;
    server.onRequest = null;
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'warn').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
  });

  afterAll(async () => {
    const db = getOfflineDb(USER);
    db.close();
    await Dexie.delete(db.name);
  });

  describe('an account past the 1,000-row cap', () => {
    it('puts every note, tag and tag link on a new device', async () => {
      server.tables = {
        notes: many(1500, serverNote),
        tags: many(1100, serverTag),
        note_tags: many(1500, serverLink),
      };

      await hydrateFromServer(USER);

      expect(await counts()).toEqual({ notes: 1500, tags: 1100, links: 1500 });
      const oldest = await getOfflineDb(USER).notes.get(noteId(1499));
      expect(oldest?.encryptedPayload).toBe('ciphertext-1499');
      expect(await hydrationStatus()).toBe('complete');
    });

    it('removes nothing when it runs again', async () => {
      server.tables = {
        notes: many(1010, serverNote),
        tags: many(1010, serverTag),
        note_tags: many(1010, serverLink),
      };
      await hydrateFromServer(USER);
      expect(await counts()).toEqual({ notes: 1010, tags: 1010, links: 1010 });

      await hydrateFromServer(USER);

      expect(await counts()).toEqual({ notes: 1010, tags: 1010, links: 1010 });
    });

    it('holds every link when one note\'s links fall on both sides of a page edge', async () => {
      // 999 links on the first note, then 4 on the second: the edge is inside the second.
      server.tables = {
        notes: many(2, serverNote),
        tags: many(999, serverTag),
        note_tags: [
          ...Array.from({ length: 999 }, (_, n) => ({ note_id: noteId(0), tag_id: tagId(n) })),
          ...Array.from({ length: 4 }, (_, n) => ({ note_id: noteId(1), tag_id: tagId(n) })),
        ],
      };

      await hydrateFromServer(USER);

      expect(await getOfflineDb(USER).noteTags.where('noteId').equals(noteId(1)).count()).toBe(4);
      expect((await counts()).links).toBe(1003);
    });

    it('still removes a synced note, tag and link the server no longer has', async () => {
      server.tables = {
        notes: many(1010, serverNote),
        tags: many(5, serverTag),
        note_tags: many(1010, serverLink),
      };
      const db = getOfflineDb(USER);
      await db.notes.put(localNote('gone-note'));
      await db.tags.put({
        id: 'gone-tag', userId: USER, name: 'gone', color: 'stone', createdAt: 1,
        syncStatus: 'synced', lastSyncedAt: 1, serverUpdatedAt: 1, localUpdatedAt: 1,
      });
      await db.noteTags.put({ noteId: 'gone-note', tagId: 'gone-tag', syncStatus: 'synced', lastSyncedAt: 1 });

      await hydrateFromServer(USER);

      expect(await db.notes.get('gone-note')).toBeUndefined();
      expect(await db.tags.get('gone-tag')).toBeUndefined();
      expect(await db.noteTags.get(['gone-note', 'gone-tag'])).toBeUndefined();
    });
  });

  describe('a read that fails part way', () => {
    it.each(['notes', 'tags', 'note_tags'])('changes nothing when the second page of %s fails', async (failing) => {
      server.tables = {
        notes: many(1010, serverNote),
        tags: many(1010, serverTag),
        note_tags: many(1010, serverLink),
      };
      server.fail = (table, from) => (table === failing && from > 0 ? { message: `${failing} page 2 down` } : null);
      const db = getOfflineDb(USER);
      await db.notes.put(localNote('only-here'));
      await db.noteTags.put({ noteId: 'only-here', tagId: 'some-tag', syncStatus: 'synced', lastSyncedAt: 1 });

      await expect(hydrateFromServer(USER)).rejects.toThrow(`${failing} page 2 down`);

      expect(await counts()).toEqual({ notes: 1, tags: 0, links: 1 });
      expect(await hydrationStatus()).toBe('never');
    });

    it('reports a failure on the first page and stays due', async () => {
      server.fail = (table) => (table === 'notes' ? { message: 'notes down' } : null);

      await expect(hydrateFromServer(USER)).rejects.toThrow('notes down');

      expect(await hydrationStatus()).toBe('never');
    });
  });

  describe('unsynced local work', () => {
    it('sends no request while a change is queued', async () => {
      const note = await seedOfflineNote(USER, 'Local only', '<p>Keep me</p>');

      await hydrateFromServer(USER);

      expect((await getOfflineDb(USER).notes.get(note.id))?.title).toBe('Local only');
      expect(server.requests).toEqual([]);
    });

    it('keeps a conflicted note when the server copy is on the second page', async () => {
      server.tables.notes = many(1500, serverNote);
      const db = getOfflineDb(USER);
      await db.notes.put(
        localNote(noteId(1200), { title: 'Keep conflict', content: '<p>Local</p>', syncStatus: 'conflict' })
      );

      await hydrateFromServer(USER);

      const kept = await db.notes.get(noteId(1200));
      expect(kept?.syncStatus).toBe('conflict');
      expect(kept?.title).toBe('Keep conflict');
      expect(kept?.content).toBe('<p>Local</p>');
      expect((await counts()).notes).toBe(1500);
      expect(await hydrationStatus()).toBe('complete');
    });

    it('keeps a note written here while a later page is loading', async () => {
      server.tables.notes = many(1500, serverNote);
      const db = getOfflineDb(USER);
      server.onRequest = async (table, from) => {
        if (table === 'notes' && from === 1000) {
          await db.notes.put(localNote('written-during', { syncStatus: 'pending', title: 'New words' }));
        }
      };

      await hydrateFromServer(USER);

      expect((await db.notes.get('written-during'))?.title).toBe('New words');
      expect((await counts()).notes).toBe(1501);
    });
  });

  describe('the pull marks', () => {
    const mark = (table: 'notes' | 'tags') => readPullMark(USER, table);
    const timeOf = (row: Row) => Date.parse(String(row.updated_at));

    it('are at the newest rows read, so the first pull does not read them all again', async () => {
      server.tables = { notes: many(1010, serverNote), tags: many(3, serverTag), note_tags: [] };
      await hydrateFromServer(USER);
      expect(await mark('notes')).toBe(Math.max(...server.tables.notes.map(timeOf)));
      expect(await mark('tags')).toBe(Math.max(...server.tables.tags.map(timeOf)));
    });

    it('stop before a note that was left alone', async () => {
      server.tables.notes = many(5, serverNote);
      await getOfflineDb(USER).notes.put(localNote(noteId(2), { syncStatus: 'pending' }));
      await hydrateFromServer(USER);
      expect(await mark('notes')).toBeLessThan(timeOf(server.tables.notes[2]));
    });

    it('stay unset when a read fails', async () => {
      server.tables.notes = many(5, serverNote);
      server.fail = (table) => (table === 'note_tags' ? { message: 'links down' } : null);
      await expect(hydrateFromServer(USER)).rejects.toThrow('links down');
      expect(await mark('notes')).toBe(0);
    });
  });

  describe('a small library', () => {
    it('takes one request per table', async () => {
      server.tables = { notes: many(3, serverNote), tags: many(2, serverTag), note_tags: many(2, serverLink) };

      await hydrateFromServer(USER);

      expect(await counts()).toEqual({ notes: 3, tags: 2, links: 2 });
      expect(server.requests.map((r) => r.table).sort()).toEqual(['note_tags', 'notes', 'tags']);
    });

    it('completes with nothing on the server', async () => {
      await hydrateFromServer(USER);

      expect(await counts()).toEqual({ notes: 0, tags: 0, links: 0 });
      expect(await hydrationStatus()).toBe('complete');
    });
  });

  describe('a device that hydrated before the reads were paged', () => {
    const seedRecord = (cacheSchemaVersion: number) =>
      getOfflineDb(USER).meta.put({
        key: 'hydration', status: 'complete', lastHydratedAt: 1, cacheSchemaVersion, updatedAt: 1,
      });

    it('downloads again and gets the notes it lacked', async () => {
      server.tables.notes = many(1010, serverNote);
      const db = getOfflineDb(USER);
      await db.notes.bulkPut(Array.from({ length: 1000 }, (_, n) => localNote(noteId(n))));
      await seedRecord(1);
      expect(await needsHydration(USER)).toBe(true);

      await hydrateFromServer(USER);

      expect((await counts()).notes).toBe(1010);
      expect(await needsHydration(USER)).toBe(false);
    });

    it('waits while a change is queued, and is still due after', async () => {
      await seedRecord(1);
      await seedOfflineNote(USER, 'Local only', '<p>Keep me</p>');
      expect(await needsHydration(USER)).toBe(false);

      await getOfflineDb(USER).syncQueue.clear();
      expect(await needsHydration(USER)).toBe(true);
    });

    it('does not download again once the record is current', async () => {
      await seedRecord(OFFLINE_CACHE_SCHEMA_VERSION);
      expect(await needsHydration(USER)).toBe(false);
    });
  });
});
