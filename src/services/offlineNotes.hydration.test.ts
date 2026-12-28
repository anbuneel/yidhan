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
    private newerThan: { column: string; value: string } | null = null;
    private readonly table: string;

    constructor(table: string) {
      this.table = table;
    }
    select() {
      return this;
    }
    gt(column: string, value: string) {
      this.newerThan = { column, value };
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

      const { newerThan } = this;
      const rows = (server.tables[table] ?? []).filter((row) =>
        !newerThan || Date.parse(String(row[newerThan.column])) > Date.parse(newerThan.value));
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

import {
  clearOfflineData, deleteNoteFromServer, hydrateFromServer, needsHydration, permanentDeleteNoteOffline,
  softDeleteNoteOffline, upsertNoteFromServer,
} from './offlineNotes';
import { fullSync } from './syncEngine';
import { updateTagOffline } from './offlineTags';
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

  // The app opens after 10 seconds, so the rest of a slow download runs beside syncs, live
  // updates and the reader's own changes (#493).
  describe('a download that ends after something else has changed the store', () => {
    const db = () => getOfflineDb(USER);
    const later = (minutes: number) => new Date(Date.UTC(2026, 0, 2) + minutes * 60_000).toISOString();
    const changed = (n: number, words: string, minutes = 0): Row => ({
      ...serverNote(n), encrypted_payload: words, content_hash: `hash-${words}`,
      updated_at: later(minutes), display_updated_at: later(minutes),
    });
    const wordsOf = async (n: number) => (await db().notes.get(noteId(n)))?.encryptedPayload;
    const live = (row: Row) => upsertNoteFromServer(USER, {
      id: String(row.id), title: '', content: '', pinned: Boolean(row.pinned), tags: [],
      createdAt: new Date(String(row.created_at)), updatedAt: new Date(String(row.display_updated_at)),
      serverUpdatedAt: new Date(String(row.updated_at)), deletedAt: row.deleted_at ? new Date(String(row.deleted_at)) : null,
      encryptedPayload: String(row.encrypted_payload), encryptionIv: String(row.encryption_iv), encryptionVersion: 1,
      contentHash: String(row.content_hash),
    });

    /** Run `meanwhile` when the notes and tags have been read, and the links have not. */
    async function hydrateWhile(meanwhile: () => Promise<unknown>, signal?: AbortSignal) {
      server.onRequest = async (table) => {
        if (table !== 'note_tags') return;
        server.onRequest = null;
        await meanwhile();
      };
      await hydrateFromServer(USER, signal);
      expect(server.onRequest).toBeNull();
    }

    beforeEach(() => {
      server.tables = { notes: many(3, serverNote), tags: many(2, serverTag), note_tags: many(3, serverLink) };
    });

    it('keeps the newer version a sync stored', async () => {
      await hydrateWhile(async () => {
        server.tables.notes[1] = changed(1, 'newer');
        await fullSync(USER);
      });
      expect(await wordsOf(1)).toBe('newer');
      await fullSync(USER);
      expect(await wordsOf(1)).toBe('newer');
      expect(await counts()).toEqual({ notes: 3, tags: 2, links: 3 });
      expect(await readPullMark(USER, 'notes')).toBe(Date.parse(later(0)));
    });

    it('keeps a newer version that came live, a fade included', async () => {
      await hydrateWhile(async () => {
        await live(changed(1, 'live'));
        await live({ ...changed(2, 'ciphertext-2'), deleted_at: later(0) });
      });
      expect(await wordsOf(1)).toBe('live');
      expect((await db().notes.get(noteId(2)))?.deletedAt).toBe(Date.parse(later(0)));
    });

    it('stores a downloaded version that is newer or as new, whatever this clock says', async () => {
      const time = Date.parse(String(serverNote(0).updated_at));
      const ahead = Date.now() + 86_400_000;
      await db().notes.bulkPut([
        localNote(noteId(0), { lastSyncedAt: time, localUpdatedAt: ahead }),
        localNote(noteId(1), { lastSyncedAt: 1, localUpdatedAt: ahead }),
        localNote(noteId(2), { lastSyncedAt: null, localUpdatedAt: ahead }),
      ]);
      await hydrateFromServer(USER);
      expect([await wordsOf(0), await wordsOf(1), await wordsOf(2)]).toEqual(['ciphertext-0', 'ciphertext-1', 'ciphertext-2']);
    });

    it('keeps a note that arrived meanwhile, by a sync or live', async () => {
      await hydrateWhile(async () => {
        server.tables.notes.push(changed(7, 'synced'));
        await fullSync(USER);
        server.tables.notes.push(changed(8, 'live', 1));
        await live(changed(8, 'live', 1));
      });
      expect([await wordsOf(7), await wordsOf(8)]).toEqual(['synced', 'live']);
    });

    it('keeps tags and tag links that a sync changed', async () => {
      await hydrateWhile(async () => {
        server.tables.tags[0] = { ...serverTag(0), name: 'renamed', updated_at: later(0) };
        server.tables.tags.push({ ...serverTag(4), updated_at: later(1) });
        await fullSync(USER);
        // What the download reads next. The sync's own pull keeps the links from here on.
        server.tables.note_tags = [];
      });
      expect((await db().tags.toArray()).map((tag) => tag.name).sort()).toEqual(['renamed', 'tag 1', 'tag 4']);
      expect((await counts()).links).toBe(3);
    });

    it('does not bring back a note deleted for good here, sent or not', async () => {
      await hydrateWhile(async () => {
        await fullSync(USER);
        await softDeleteNoteOffline(USER, noteId(0));
        await softDeleteNoteOffline(USER, noteId(1));
        await db().syncQueue.clear();
        await permanentDeleteNoteOffline(USER, noteId(0));
        await permanentDeleteNoteOffline(USER, noteId(1));
        await db().syncQueue.where('entityId').equals(noteId(0)).delete(); // The server has taken this one.
      });
      expect(await wordsOf(0)).toBeUndefined();
      expect(await wordsOf(1)).toBeUndefined();
      expect(await wordsOf(2)).toBe('ciphertext-2');
    });

    it('does not bring back a note another device deleted for good', async () => {
      await db().notes.put(localNote(noteId(0), { lastSyncedAt: 1 }));
      await hydrateWhile(() => deleteNoteFromServer(USER, noteId(0)));
      expect(await wordsOf(0)).toBeUndefined();
    });

    it('keeps unsent words, a waiting fade and a waiting rename, and reads those rows again', async () => {
      await hydrateWhile(async () => {
        await fullSync(USER);
        await db().notes.update(noteId(1), { syncStatus: 'pending', encryptedPayload: 'unsent', contentHash: 'unsent' });
        await softDeleteNoteOffline(USER, noteId(2));
        await updateTagOffline(USER, tagId(0), { name: 'mine' });
      });
      expect(await wordsOf(1)).toBe('unsent');
      expect((await db().notes.get(noteId(2)))?.deletedAt).not.toBeNull();
      expect(await db().tags.get(tagId(0))).toMatchObject({ name: 'mine', syncStatus: 'pending' });
      expect(await db().syncQueue.count()).toBe(2);
      expect(await readPullMark(USER, 'notes')).toBeLessThan(Date.parse(String(serverNote(2).updated_at)));
      expect(await readPullMark(USER, 'tags')).toBeLessThan(Date.parse(String(serverTag(0).updated_at)));
    });

    it('keeps tag links changed here while it ran', async () => {
      server.tables.note_tags.push({ note_id: noteId(0), tag_id: tagId(1) });
      server.tables.tags = many(5, serverTag);
      const link = (note: number, tag: number) => ({ noteId: noteId(note), tagId: tagId(tag), syncStatus: 'synced' as const, lastSyncedAt: 1 });
      await db().noteTags.bulkPut([link(0, 0), link(0, 1), link(2, 4)]);
      await hydrateWhile(async () => {
        await db().noteTags.delete([noteId(0), tagId(1)]);
        await db().noteTags.put({ ...link(1, 3), lastSyncedAt: Date.now() });
      });
      const links = (await db().noteTags.toArray()).map((l) => `${l.noteId}:${l.tagId}`).sort();
      // 2:4 is gone from the server, 0:1 was removed here, 1:3 was sent here.
      expect(links).toEqual([`${noteId(0)}:${tagId(0)}`, `${noteId(1)}:${tagId(1)}`, `${noteId(1)}:${tagId(3)}`, `${noteId(2)}:${tagId(2)}`]);
    });

    it('waits for a sync that is running, which does not wait for it', async () => {
      let sync: Promise<unknown> = Promise.resolve();
      let release = () => {};
      const held = new Promise<void>((resolve) => { release = resolve; });
      const order: string[] = [];
      await Promise.all([
        hydrateWhile(async () => {
          const started = new Promise<void>((resolve) => {
            server.onRequest = async (table) => {
              if (table !== 'tags') return;
              server.onRequest = null;
              resolve();
              await held;
            };
          });
          sync = fullSync(USER).then(() => { order.push('sync'); });
          await started;
        }).then(() => { order.push('download'); }),
        new Promise((resolve) => setTimeout(resolve, 100)).then(() => release()),
      ]);
      await sync;
      expect(order).toEqual(['sync', 'download']);
      expect(await counts()).toEqual({ notes: 3, tags: 2, links: 3 });
    });

    it('writes nothing after a sign-out, and does not make the deleted store again', async () => {
      const abort = new AbortController();
      await hydrateWhile(async () => {
        abort.abort();
        await clearOfflineData();
      }, abort.signal);
      expect(await Dexie.getDatabaseNames()).not.toContain(`yidhan-offline-${USER}`);
    });

    it('leaves the next user\'s store open and empty', async () => {
      const abort = new AbortController();
      const next = 'test-user-hydration-next';
      let nextDb = getOfflineDb(USER);
      await hydrateWhile(async () => {
        abort.abort();
        nextDb = getOfflineDb(next);
        await nextDb.open();
      }, abort.signal);
      expect(getOfflineDb(next)).toBe(nextDb);
      expect(nextDb.isOpen()).toBe(true);
      expect(await nextDb.notes.count()).toBe(0);
      await nextDb.delete();
      expect((await counts()).notes).toBe(0);
      expect(await needsHydration(USER)).toBe(true);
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
