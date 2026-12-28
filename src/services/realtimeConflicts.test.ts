/**
 * One device's store and sync engine against another device's writes that arrive live.
 *
 * The encryption, the offline store, `toNote` and the sync engine are the real ones. Only
 * the Supabase client is fake: an in-memory `notes` table that sets `updated_at` as the
 * database trigger does, and a list of realtime events that a test delivers when it likes.
 */
import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it, vi } from 'vitest';

vi.mock('../lib/supabase', async () => (await import('../test/fakeNotesServer')).fakeSupabase());
vi.mock('./noteTagSync', () => ({ reconcileNoteTags: async () => 0, markNoteTagSynced: async () => {} }));

import { subscribeToNotes } from './notes';
import { restoreNoteOffline, softDeleteNoteOffline, toggleNotePinOffline, recordRefusedSoftDelete, upsertNoteFromServer } from './offlineNotes';
import { createEncryptedNote, createEncryptedNotesBatch, fetchDecryptedNotes, updateEncryptedNote } from './encryptedNotes';
import { clearSyncState, fullSync, setConflictHandler, type ConflictInfo, type ServerNoteVersion } from './syncEngine';
import { decryptNote, encryptNote, importAesKey, importHmacKey, type DerivedKeys } from '../lib/encryption';
import { getOfflineDb } from '../lib/offlineDb';
import { events, serverInsert, serverUpdate, srv, table, type RealtimeEvent } from '../test/fakeNotesServer';

const USER = 'u';
const db = getOfflineDb(USER);
let keys: DerivedKeys;
let conflicts: ConflictInfo[];
let delivery: Promise<unknown> = Promise.resolve();
let applied: boolean[] = [];

/** Clocks here have millisecond steps, and two edits must not share one. */
const tick = () => new Promise((resolve) => setTimeout(resolve, 3));

async function deliver(list: RealtimeEvent[] = events.splice(0)) {
  applied = [];
  for (const [event, row] of list) srv.handlers[event]({ new: row, old: row });
  await delivery;
}

async function otherDeviceWrites(id: string, text: string) {
  const e = await encryptNote(id, USER, 't', text, keys);
  return serverUpdate(id, {
    encrypted_payload: e.ciphertext, encryption_iv: e.iv, encryption_version: e.version, content_hash: e.contentHash,
  });
}

async function serverText(id: string) {
  const row = table.get(id)!;
  return (await decryptNote(id, USER, { ciphertext: row.encrypted_payload!, iv: row.encryption_iv! }, keys.encryptionKey)).content;
}

const localText = async () => (await fetchDecryptedNotes(USER, keys)).map((note) => note.content);
const edit = (id: string, text: string) => updateEncryptedNote(USER, id, 't', text, keys);

async function syncedNote(): Promise<string> {
  const note = await createEncryptedNote(USER, 't', '<p>base</p>', keys);
  await fullSync(USER);
  await deliver();
  expect((await db.notes.get(note.id))!.syncStatus).toBe('synced');
  await tick();
  return note.id;
}

beforeEach(async () => {
  Object.defineProperty(navigator, 'onLine', { value: true, configurable: true });
  vi.spyOn(console, 'log').mockImplementation(() => {});
  vi.spyOn(console, 'error').mockImplementation(() => {});
  table.clear();
  events.length = 0;
  Object.assign(srv, { last: 0, skew: 0, loseNextReply: false });
  await db.notes.clear();
  await db.syncQueue.clear();
  await db.conflicts.clear();
  // The pull mark too: a test with the server clock ahead leaves it in the future.
  await db.meta.clear();
  const aes = crypto.getRandomValues(new Uint8Array(32));
  const hmac = crypto.getRandomValues(new Uint8Array(32));
  keys = {
    encryptionKey: await importAesKey(aes), hashKey: await importHmacKey(hmac),
    salt: new Uint8Array(16), rawEncryptionKey: aes, rawHashKey: hmac,
  };
  conflicts = [];
  setConflictHandler((conflict) => conflicts.push(conflict));
  const apply = (note: Parameters<typeof upsertNoteFromServer>[1]) => {
    delivery = delivery.then(async () => { applied.push(await upsertNoteFromServer(USER, note)); });
  };
  subscribeToNotes(USER, apply, apply, () => {});
});

describe('an edit from another device that arrives live over unsent words', () => {
  it('leaves the words alone, and the next sync raises the conflict', async () => {
    const id = await syncedNote();
    await edit(id, '<p>words from here</p>');
    await tick();
    await otherDeviceWrites(id, '<p>words from there</p>');

    await deliver();
    expect(applied).toEqual([false]);
    expect(await localText()).toEqual(['<p>words from here</p>']);

    expect((await fullSync(USER)).conflicts).toBe(1);
    expect(conflicts).toHaveLength(1);
    expect(await serverText(id)).toBe('<p>words from there</p>');
    expect(await localText()).toEqual(['<p>words from here</p>']);
  });

  it('leaves them alone when the change that holds them is blocked', async () => {
    const id = await syncedNote();
    await edit(id, '<p>words from here</p>');
    await db.syncQueue.toCollection().modify({ status: 'blocked' });
    await tick();
    await otherDeviceWrites(id, '<p>words from there</p>');

    await deliver();

    expect(applied).toEqual([false]);
    expect(await localText()).toEqual(['<p>words from here</p>']);
  });

  it('leaves a waiting change alone when it goes back to the words the server had, and the push takes theirs', async () => {
    const id = await syncedNote();
    await edit(id, '<p>changed</p>');
    await edit(id, '<p>base</p>');
    await tick();
    await otherDeviceWrites(id, '<p>words from there</p>');

    await deliver();
    expect(applied).toEqual([false]);

    expect((await fullSync(USER)).conflicts).toBe(0);
    expect(await serverText(id)).toBe('<p>words from there</p>');
    expect(await localText()).toEqual(['<p>words from there</p>']);
  });

  it('is not written over by a push that ends after sign-out has cleared the sync state', async () => {
    const id = await syncedNote();
    await edit(id, '<p>words from here</p>');
    await tick();
    await otherDeviceWrites(id, '<p>words from there</p>');

    clearSyncState();
    await fullSync(USER);

    expect(await serverText(id)).toBe('<p>words from there</p>');
  });

  it('does not replace a note already in conflict, or clear its mark', async () => {
    const id = await syncedNote();
    await edit(id, '<p>words from here</p>');
    await tick();
    await otherDeviceWrites(id, '<p>words from there</p>');
    await fullSync(USER);
    await tick();
    await otherDeviceWrites(id, '<p>more from there</p>');

    await deliver();

    expect(await localText()).toEqual(['<p>words from here</p>']);
    expect((await db.notes.get(id))!.syncStatus).toBe('conflict');
  });

  it.each([0, 1500])('does not take this device\'s own echo over newer words, server clock %i ms ahead', async (skew) => {
    const id = await syncedNote();
    srv.skew = skew;
    await edit(id, '<p>one</p>');
    await fullSync(USER);
    await tick();
    await edit(id, '<p>one two</p>');

    await deliver();
    expect(await localText()).toEqual(['<p>one two</p>']);

    expect((await fullSync(USER)).conflicts).toBe(0);
    expect(await serverText(id)).toBe('<p>one two</p>');
  });

  it('still applies when this device has nothing unsent', async () => {
    const id = await syncedNote();
    await otherDeviceWrites(id, '<p>words from there</p>');

    await deliver();

    expect(applied).toEqual([true]);
    expect(await localText()).toEqual(['<p>words from there</p>']);
    expect((await db.notes.get(id))!.syncStatus).toBe('synced');
  });

  it('still applies over a waiting pin, whose words are all on the server', async () => {
    const id = await syncedNote();
    await toggleNotePinOffline(USER, id, true);
    await tick();
    await otherDeviceWrites(id, '<p>words from there</p>');

    await deliver();
    expect(await localText()).toEqual(['<p>words from there</p>']);

    expect((await fullSync(USER)).conflicts).toBe(0);
    expect(table.get(id)!.pinned).toBe(true);
    expect((await db.notes.get(id))!.syncStatus).toBe('synced');
  });

  it('heals a note left pending with nothing to send', async () => {
    const id = await syncedNote();
    await db.notes.update(id, { syncStatus: 'pending' });
    await otherDeviceWrites(id, '<p>words from there</p>');

    await deliver();

    expect(await localText()).toEqual(['<p>words from there</p>']);
    expect((await db.notes.get(id))!.syncStatus).toBe('synced');
  });
});

describe('a fade from another device', () => {
  it('is a conflict over unsent words', async () => {
    const id = await syncedNote();
    await edit(id, '<p>words from here</p>');
    await tick();
    serverUpdate(id, { deleted_at: new Date().toISOString() });

    await deliver();
    expect(applied).toEqual([false]);
    expect((await recordRefusedSoftDelete(USER, table.get(id)! as unknown as ServerNoteVersion)).conflict).toBe(true);

    expect((await fullSync(USER)).conflicts).toBe(1);
    expect(await localText()).toEqual(['<p>words from here</p>']);
  });

  it('is not a conflict when only a pin is waiting', async () => {
    const id = await syncedNote();
    serverUpdate(id, { deleted_at: new Date().toISOString() });
    await tick();
    await toggleNotePinOffline(USER, id, true);

    await deliver();
    expect(applied).toEqual([false]);
    expect(await recordRefusedSoftDelete(USER, table.get(id)! as unknown as ServerNoteVersion)).toEqual({ conflict: false });
  });

  it('does not come back as an echo after this device restored the note', async () => {
    const id = await syncedNote();
    await softDeleteNoteOffline(USER, id);
    await fullSync(USER);
    await tick();
    await restoreNoteOffline(USER, id);

    await deliver();

    expect(applied).toEqual([false]);
    expect((await db.notes.get(id))!.deletedAt).toBeNull();
  });
});

/**
 * A live update can arrive after a newer version is already here (#491). The server's time
 * decides which is newer: every version this device stores carries it.
 */
describe('a live update older than the version stored here', () => {
  /** Two saves from here, both synced. Returns the live updates, which have not arrived. */
  async function twoSavedVersions() {
    const id = await syncedNote();
    await edit(id, '<p>one</p>');
    await fullSync(USER);
    await tick();
    await edit(id, '<p>one two</p>');
    await fullSync(USER);
    await tick();
    const [first, second] = events.splice(0);
    return { id, first, second };
  }

  // The device's clock must not matter: only the server's times are compared.
  it.each([-60_000, 0, 60_000])('is not stored when it is an earlier save from here, server clock %i ms off', async (skew) => {
    srv.skew = skew;
    const { id, first } = await twoSavedVersions();
    const before = await db.notes.get(id);

    await deliver([first]);

    expect(applied).toEqual([false]);
    expect(await db.notes.get(id)).toEqual(before);
    expect(await localText()).toEqual(['<p>one two</p>']);
  });

  it('cannot make the next save replace the newer words on the server', async () => {
    const { id, first } = await twoSavedVersions();
    await deliver([first]);

    // The reader adds to the text this device shows.
    await edit(id, (await localText())[0].replace('</p>', ' three</p>'));

    expect((await fullSync(USER)).conflicts).toBe(0);
    expect(await serverText(id)).toBe('<p>one two three</p>');
  });

  it('is not stored when it is another device\'s save and a pull has taken the newer one', async () => {
    const id = await syncedNote();
    await otherDeviceWrites(id, '<p>there one</p>');
    await tick();
    await otherDeviceWrites(id, '<p>there one two</p>');
    const [first, second] = events.splice(0);
    await fullSync(USER);

    await deliver([first]);
    expect(applied).toEqual([false]);
    expect(await localText()).toEqual(['<p>there one two</p>']);

    // The same version again is not older. It changes nothing.
    await deliver([second]);
    expect(await localText()).toEqual(['<p>there one two</p>']);
    expect((await db.notes.get(id))!.syncStatus).toBe('synced');
  });

  it('is not stored under a waiting pin when the server clock is ahead of this one', async () => {
    srv.skew = 60_000;
    const { id, first } = await twoSavedVersions();
    await toggleNotePinOffline(USER, id, true);

    await deliver([first]);
    expect(applied).toEqual([false]);
    expect(await localText()).toEqual(['<p>one two</p>']);

    await fullSync(USER);
    expect(table.get(id)!.pinned).toBe(true);
    expect(await serverText(id)).toBe('<p>one two</p>');
  });

  it('does not fade a note that was restored after it, or raise a conflict over new words', async () => {
    const id = await syncedNote();
    const fadedRow = serverUpdate(id, { deleted_at: new Date().toISOString() });
    await tick();
    serverUpdate(id, { deleted_at: null });
    const [fade] = events.splice(0);
    await fullSync(USER);

    await deliver([fade]);
    expect(applied).toEqual([false]);
    expect((await db.notes.get(id))!.deletedAt).toBeNull();

    await edit(id, '<p>words from here</p>');
    await deliver([fade]);
    expect(applied).toEqual([false]);
    expect(await recordRefusedSoftDelete(USER, fadedRow as unknown as ServerNoteVersion)).toEqual({ conflict: false });
    expect((await fullSync(USER)).conflicts).toBe(0);
    expect(await serverText(id)).toBe('<p>words from here</p>');
  });

  it('does not bring back a note that was faded after it', async () => {
    const id = await syncedNote();
    await otherDeviceWrites(id, '<p>there one</p>');
    await tick();
    serverUpdate(id, { deleted_at: new Date().toISOString() });
    const [write] = events.splice(0);
    await fullSync(USER);

    await deliver([write]);

    expect(applied).toEqual([false]);
    expect((await db.notes.get(id))!.deletedAt).not.toBeNull();
  });

  it('does not put an older fade in place of the version a conflict holds', async () => {
    const id = await syncedNote();
    await edit(id, '<p>words from here</p>');
    await tick();
    const fadedRow = serverUpdate(id, { deleted_at: new Date().toISOString() });
    await tick();
    const newest = await otherDeviceWrites(id, '<p>words from there</p>').then(() => serverUpdate(id, { deleted_at: null }));
    const [fade] = events.splice(0);
    expect((await fullSync(USER)).conflicts).toBe(1);

    await deliver([fade]);
    expect(await recordRefusedSoftDelete(USER, fadedRow as unknown as ServerNoteVersion)).toEqual({ conflict: false });

    const stored = await db.conflicts.where('entityId').equals(id).first();
    expect((stored!.serverVersion as ServerNoteVersion).updated_at).toBe(newest.updated_at);
    expect((await db.notes.get(id))!.syncStatus).toBe('conflict');
  });
});

describe('a live update that is not older is still stored', () => {
  it.each([-60_000, 60_000])('a pin, a fade and a restore made elsewhere, server clock %i ms off', async (skew) => {
    srv.skew = skew;
    const id = await syncedNote();

    serverUpdate(id, { pinned: true });
    await deliver();
    expect(applied).toEqual([true]);
    expect((await db.notes.get(id))!.pinned).toBe(true);

    serverUpdate(id, { deleted_at: new Date().toISOString() });
    await deliver();
    expect(applied).toEqual([true]);
    expect((await db.notes.get(id))!.deletedAt).not.toBeNull();

    serverUpdate(id, { deleted_at: null });
    await deliver();
    expect(applied).toEqual([true]);
    expect((await db.notes.get(id))!.deletedAt).toBeNull();
  });

  // Two writes can share a millisecond, which is all this device keeps of the time.
  it('one with the same time but another pin', async () => {
    const id = await syncedNote();
    await deliver([['UPDATE', { ...table.get(id)!, pinned: true }]]);

    expect(applied).toEqual([true]);
    expect((await db.notes.get(id))!.pinned).toBe(true);
  });

  it('one for a note whose stored version is missing', async () => {
    const id = await syncedNote();
    await otherDeviceWrites(id, '<p>words from there</p>');
    await db.notes.update(id, { lastSyncedAt: null, serverUpdatedAt: null });

    await deliver();

    expect(applied).toEqual([true]);
    expect(await localText()).toEqual(['<p>words from there</p>']);
  });
});

describe('no conflict when no other words are on the server', () => {
  const old = new Date('2020-01-05T00:00:00Z');
  const importOne = async (date?: Date) => (await createEncryptedNotesBatch(
    USER, [{ title: 't', content: '<p>imported</p>', createdAt: date, updatedAt: date }], keys
  ))[0].id;

  it.each([['with its old date', old], ['dated now', undefined]])(
    'an imported note %s, edited after its own echo',
    async (_name, date) => {
      const id = await importOne(date);
      await fullSync(USER);
      await deliver();
      const local = (await db.notes.get(id))!;
      expect(local.lastSyncedAt).toBe(Date.parse(table.get(id)!.updated_at));
      if (date) expect(local.updatedAt).toBe(date.getTime());

      await edit(id, '<p>imported, then edited</p>');

      expect((await fullSync(USER)).conflicts).toBe(0);
      expect(await serverText(id)).toBe('<p>imported, then edited</p>');
    }
  );

  it('a note imported on another device, edited here before a pull', async () => {
    const e = await encryptNote('imported-there', USER, 't', '<p>imported</p>', keys);
    serverInsert({
      id: 'imported-there', title: '', content: '', created_at: old.toISOString(), display_updated_at: old.toISOString(),
      encrypted_payload: e.ciphertext, encryption_iv: e.iv, encryption_version: e.version, content_hash: e.contentHash,
    });
    await deliver();
    await edit('imported-there', '<p>edited here</p>');

    expect((await fullSync(USER)).conflicts).toBe(0);
    expect(await serverText('imported-there')).toBe('<p>edited here</p>');
  });

  it('a note whose sync time an earlier version stored wrong', async () => {
    const id = await syncedNote();
    // A newer synced note, so that no pull reads this one again.
    await syncedNote();
    await db.notes.update(id, { lastSyncedAt: old.getTime(), serverUpdatedAt: old.getTime() });
    await edit(id, '<p>edited here</p>');

    expect((await fullSync(USER)).conflicts).toBe(0);
    expect(await serverText(id)).toBe('<p>edited here</p>');
  });

  it('a save whose answer was lost, then more words', async () => {
    const id = await syncedNote();
    await edit(id, '<p>one</p>');
    srv.loseNextReply = true;
    await fullSync(USER);
    expect(await serverText(id)).toBe('<p>one</p>');
    await tick();
    await edit(id, '<p>one two</p>');

    expect((await fullSync(USER)).conflicts).toBe(0);
    expect(await serverText(id)).toBe('<p>one two</p>');
  });

  it('but it is one when another device wrote after that lost answer', async () => {
    const id = await syncedNote();
    await edit(id, '<p>one</p>');
    srv.loseNextReply = true;
    await fullSync(USER);
    await tick();
    await edit(id, '<p>one two</p>');
    await otherDeviceWrites(id, '<p>words from there</p>');

    expect((await fullSync(USER)).conflicts).toBe(1);
    expect(await serverText(id)).toBe('<p>words from there</p>');
  });

  it('a pin from another device under words edited here, and the pin is kept on both', async () => {
    const id = await syncedNote();
    await edit(id, '<p>edited here</p>');
    await tick();
    serverUpdate(id, { pinned: true });

    expect((await fullSync(USER)).conflicts).toBe(0);
    expect(await serverText(id)).toBe('<p>edited here</p>');
    expect(table.get(id)!.pinned).toBe(true);
    expect((await db.notes.get(id))!.pinned).toBe(true);
  });
});
