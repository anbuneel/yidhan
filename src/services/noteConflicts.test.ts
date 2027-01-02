/**
 * Conflicts the reader has not settled yet, and pins, fades and restores made while
 * another device wrote.
 *
 * Encryption, IndexedDB, the sync engine and `resolveConflict` are the real ones. Only the
 * Supabase client is fake (`src/test/fakeNotesServer.ts`).
 */
import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it, vi } from 'vitest';

vi.mock('../lib/supabase', async () => (await import('../test/fakeNotesServer')).fakeSupabase());
vi.mock('./noteTagSync', () => ({ reconcileNoteTags: async () => 0, markNoteTagSynced: async () => {} }));

import {
  deleteNoteFromServer, permanentDeleteNoteOffline, recordRefusedSoftDelete, restoreNoteOffline,
  softDeleteNoteOffline, toggleNotePinOffline, upsertNoteFromServer,
} from './offlineNotes';
import { createEncryptedNote, updateEncryptedNote } from './encryptedNotes';
import { conflictsToOffer, dismissStoredConflict, liveServerVersion, markNoteInConflict } from './noteConflicts';
import { subscribeToNotes } from './notes';
import { fullSync, setConflictHandler, type ConflictInfo, type NoteConflictInfo } from './syncEngine';
import { resolveConflict } from '../hooks/useSyncEngine';
import { decryptNote, encryptNote, importAesKey, importHmacKey, type DerivedKeys } from '../lib/encryption';
import { getOfflineDb } from '../lib/offlineDb';
import type { DbNote } from '../types/database';
import type { Note } from '../types';
import { serverDelete, serverUpdate, srv, table } from '../test/fakeNotesServer';

const USER = 'u';
const HERE = '<p>words from here</p>';
const THERE = '<p>words from there</p>';
const db = getOfflineDb(USER);
let keys: DerivedKeys;
/** Every time the engine asked for the screen to open. */
let opened: ConflictInfo[];

/** Clocks here have millisecond steps, and two edits must not share one. */
const tick = () => new Promise((resolve) => setTimeout(resolve, 3));
const sync = async () => { await tick(); return fullSync(USER); };
const edit = (id: string, text: string) => updateEncryptedNote(USER, id, 't', text, keys);
const local = async (id: string) => (await db.notes.get(id))!;
const statusOf = async (id: string) => (await local(id)).syncStatus;

async function textOf(id: string, ciphertext: string, iv: string) {
  return (await decryptNote(id, USER, { ciphertext, iv }, keys.encryptionKey)).content;
}
async function serverText(id: string) {
  const row = table.get(id)!;
  return textOf(id, row.encrypted_payload!, row.encryption_iv!);
}
async function localText(id: string) {
  const note = await local(id);
  return textOf(id, note.encryptedPayload!, note.encryptionIv!);
}
/** The text of every note on this device but one: the copies a resolution made. */
async function copiesBeside(id: string) {
  const others = (await db.notes.toArray()).filter((note) => note.id !== id);
  return Promise.all(others.map((note) => localText(note.id)));
}

async function otherDeviceWrites(id: string, text = THERE) {
  await tick();
  const e = await encryptNote(id, USER, 't', text, keys);
  return serverUpdate(id, {
    encrypted_payload: e.ciphertext, encryption_iv: e.iv, encryption_version: e.version, content_hash: e.contentHash,
  });
}
/** A row as the realtime subscription hands it to the app. */
function asLiveNote(row: DbNote): Note {
  let note: Note;
  subscribeToNotes(USER, () => {}, (updated) => { note = updated; }, () => {});
  srv.handlers.UPDATE({ new: row, old: row });
  return note!;
}
const arrivesLive = (id: string) => upsertNoteFromServer(USER, asLiveNote(table.get(id)!));

async function syncedNote(): Promise<string> {
  const note = await createEncryptedNote(USER, 't', '<p>base</p>', keys);
  await sync();
  expect(await statusOf(note.id)).toBe('synced');
  await tick();
  return note.id;
}
/** A note edited on both devices, with the conflict found by a sync. */
async function conflictedNote(): Promise<string> {
  const id = await syncedNote();
  await edit(id, HERE);
  await otherDeviceWrites(id);
  await sync();
  expect(opened).toHaveLength(1);
  opened.length = 0;
  return id;
}
/** A note edited here and deleted for good on the other device. */
async function deletedElsewhere(): Promise<string> {
  const id = await syncedNote();
  await edit(id, HERE);
  serverDelete(id);
  expect((await deleteNoteFromServer(USER, id)).deleted).toBe(false);
  return id;
}
async function offered(id: string): Promise<NoteConflictInfo> {
  const [conflict] = await conflictsToOffer(USER, id);
  return conflict;
}

beforeEach(async () => {
  Object.defineProperty(navigator, 'onLine', { value: true, configurable: true });
  vi.spyOn(console, 'log').mockImplementation(() => {});
  vi.spyOn(console, 'error').mockImplementation(() => {});
  table.clear();
  Object.assign(srv, { last: 0, skew: 0, loseNextReply: false, duringNextRead: null });
  for (const store of [db.notes, db.syncQueue, db.conflicts, db.noteTags]) await store.clear();
  const aes = crypto.getRandomValues(new Uint8Array(32));
  const hmac = crypto.getRandomValues(new Uint8Array(32));
  keys = {
    encryptionKey: await importAesKey(aes), hashKey: await importHmacKey(hmac),
    salt: new Uint8Array(16), rawEncryptionKey: aes, rawHashKey: hmac,
  };
  opened = [];
  setConflictHandler((conflict) => opened.push(conflict));
});

/** Each leaves the note somewhere it can still be edited. */
const METADATA_CHANGES: [string, boolean, (id: string) => Promise<void>][] = [
  ['pinned', false, (id) => toggleNotePinOffline(USER, id, true)],
  ['faded', false, (id) => softDeleteNoteOffline(USER, id)],
  ['restored', true, (id) => restoreNoteOffline(USER, id)],
  ['faded and brought back', false, async (id) => {
    await softDeleteNoteOffline(USER, id);
    await restoreNoteOffline(USER, id);
  }],
];

describe('a note another device edited, while it is changed here offline', () => {
  it.each([['only edited', false, async () => {}] as (typeof METADATA_CHANGES)[number], ...METADATA_CHANGES])(
    'is a conflict when it is %s and then edited here',
    async (_name, startsFaded, change) => {
      const id = await syncedNote();
      if (startsFaded) { await softDeleteNoteOffline(USER, id); await sync(); }
      await otherDeviceWrites(id);
      await change(id);
      await tick();
      await edit(id, HERE);

      expect((await sync()).conflicts).toBe(1);

      expect(opened).toHaveLength(1);
      expect(await serverText(id)).toBe(THERE);
      expect(await localText(id)).toBe(HERE);
      expect(await statusOf(id)).toBe('conflict');
    }
  );

  it.each(METADATA_CHANGES)('gets the other words when it is only %s here', async (_name, startsFaded, change) => {
    const id = await syncedNote();
    const second = await syncedNote();
    if (startsFaded) { await softDeleteNoteOffline(USER, id); await sync(); }
    await otherDeviceWrites(id);
    await change(id);
    await tick();
    // A later write moves the pull past the first note for good.
    await toggleNotePinOffline(USER, second, true);
    await sync();
    await sync();

    expect(await localText(id)).toBe(THERE);
    expect(await local(id)).toMatchObject({
      syncStatus: 'synced',
      pinned: table.get(id)!.pinned,
      deletedAt: table.get(id)!.deleted_at === null ? null : expect.any(Number),
    });

    await tick();
    await edit(id, HERE);
    expect((await sync()).conflicts).toBe(0);
    expect(await serverText(id)).toBe(HERE);
  });

  it('keeps the fade that waits behind the pin when the pin brings the other words', async () => {
    const id = await syncedNote();
    await otherDeviceWrites(id);
    await toggleNotePinOffline(USER, id, true);
    await softDeleteNoteOffline(USER, id);
    await db.syncQueue.filter((entry) => entry.operation === 'soft_delete').modify({ status: 'blocked' });

    await sync();

    expect(await localText(id)).toBe(THERE);
    expect(await local(id)).toMatchObject({ pinned: true, deletedAt: expect.any(Number), syncStatus: 'pending' });
  });

  it('is faded here too when the other device faded it and it is only pinned here', async () => {
    const id = await syncedNote();
    serverUpdate(id, { deleted_at: new Date().toISOString() });
    await tick();
    await toggleNotePinOffline(USER, id, true);
    await sync();
    expect((await local(id)).deletedAt).not.toBeNull();
  });

  it('is a conflict when the other device faded it and it is pinned, then edited here', async () => {
    const id = await syncedNote();
    serverUpdate(id, { deleted_at: new Date().toISOString() });
    await tick();
    await toggleNotePinOffline(USER, id, true);
    await tick();
    await edit(id, HERE);
    expect((await sync()).conflicts).toBe(1);
    expect((await local(id)).deletedAt).toBeNull();
  });

  it('takes a pin the other device made, when it is restored and edited here', async () => {
    const id = await syncedNote();
    const second = await syncedNote();
    serverUpdate(id, { pinned: true });
    await softDeleteNoteOffline(USER, id);
    await restoreNoteOffline(USER, id);
    await tick();
    await edit(id, HERE);
    await toggleNotePinOffline(USER, second, true);
    expect((await sync()).conflicts).toBe(0);
    expect(await serverText(id)).toBe(HERE);
    expect(await local(id)).toMatchObject({ pinned: true, syncStatus: 'synced' });
  });

  it('sends the words with no conflict when nobody else wrote', async () => {
    const id = await syncedNote();
    await toggleNotePinOffline(USER, id, true);
    await tick();
    await edit(id, HERE);
    expect((await sync()).conflicts).toBe(0);
    expect(await serverText(id)).toBe(HERE);
    expect(await local(id)).toMatchObject({ syncStatus: 'synced', pinned: true });
  });
});

describe('a conflict the reader has not settled', () => {
  it.each(METADATA_CHANGES)('stays one when the note is %s', async (_name, _startsFaded, change) => {
    const id = await conflictedNote();
    await change(id);
    expect(await statusOf(id)).toBe('conflict');
    await sync();
    expect(await statusOf(id)).toBe('conflict');
    expect(await localText(id)).toBe(HERE);
    expect(await serverText(id)).toBe(THERE);
    expect((await offered(id)).entityId).toBe(id);
  });

  it('stays one when it was edited first and pinned after, before the sync', async () => {
    const id = await syncedNote();
    await otherDeviceWrites(id);
    await edit(id, HERE);
    await tick();
    await toggleNotePinOffline(USER, id, true);
    expect((await sync()).conflicts).toBe(1);
    expect(await statusOf(id)).toBe('conflict');
  });

  it('is kept when nothing listens for it, and the other words are not written over', async () => {
    const id = await syncedNote();
    await edit(id, HERE);
    await otherDeviceWrites(id);
    setConflictHandler(null);
    expect((await sync()).conflicts).toBe(1);
    expect(await serverText(id)).toBe(THERE);
    expect((await offered(id)).entityId).toBe(id);
  });

  it('is not opened again by later syncs', async () => {
    await conflictedNote();
    await sync();
    await sync();
    expect(opened).toHaveLength(0);
  });

  it('stays quiet after "Not now", even when the note is edited, and is offered with the new words', async () => {
    const id = await conflictedNote();
    await dismissStoredConflict(USER, id);
    await edit(id, '<p>words typed after that</p>');
    expect((await sync()).conflicts).toBe(1);
    await edit(id, '<p>more words from here</p>');
    expect((await sync()).conflicts).toBe(1);

    expect(opened).toHaveLength(0);
    expect(await serverText(id)).toBe(THERE);
    const { localVersion } = await offered(id);
    expect(await textOf(id, localVersion.encryptedPayload!, localVersion.encryptionIv!))
      .toBe('<p>more words from here</p>');
  });

  it('is offered with the newest words of the other device, which arrived live', async () => {
    const id = await conflictedNote();
    await dismissStoredConflict(USER, id);
    await otherDeviceWrites(id, '<p>later words from there</p>');
    expect(await arrivesLive(id)).toBe(false);

    expect(opened).toHaveLength(0);
    expect(await localText(id)).toBe(HERE);
    expect((await offered(id)).serverVersion.content_hash).toBe(table.get(id)!.content_hash);
  });

  it('does not take an older version that arrives late', async () => {
    const id = await conflictedNote();
    const older = asLiveNote({ ...table.get(id)! });
    await otherDeviceWrites(id, '<p>later words from there</p>');
    await sync();
    await upsertNoteFromServer(USER, older);
    expect((await offered(id)).serverVersion.content_hash).toBe(table.get(id)!.content_hash);
  });

  it('is offered as a fade when that is what the other device did', async () => {
    const id = await syncedNote();
    await edit(id, HERE);
    await tick();
    serverUpdate(id, { deleted_at: new Date().toISOString() });
    expect(await arrivesLive(id)).toBe(false);
    expect((await recordRefusedSoftDelete(USER, liveServerVersion(asLiveNote(table.get(id)!)))).conflict).toBe(true);

    const { serverVersion } = await offered(id);
    expect(serverVersion.hard_deleted).not.toBe(true);
    expect(serverVersion.deleted_at).not.toBeNull();
  });

  it('opens for a new clash after an old quiet one has ended', async () => {
    const id = await conflictedNote();
    await dismissStoredConflict(USER, id);
    // The other device ends up with the same words, so the push goes through.
    await otherDeviceWrites(id, HERE);
    await edit(id, HERE);
    await sync();
    expect(await statusOf(id)).toBe('synced');

    await tick();
    await edit(id, '<p>next words from here</p>');
    await otherDeviceWrites(id, '<p>next words from there</p>');
    await sync();
    expect(opened).toHaveLength(1);
  });

  it('is not offered once the push has gone through', async () => {
    const id = await conflictedNote();
    await otherDeviceWrites(id, HERE);
    await edit(id, HERE);
    await sync();
    expect(await conflictsToOffer(USER)).toEqual([]);
    expect(await db.conflicts.count()).toBe(0);
  });

  it('keeps its mark when it is found while an edit is being saved', async () => {
    const id = await syncedNote();
    const row = await otherDeviceWrites(id);
    const read = db.notes.get.bind(db.notes) as (key: string) => Promise<unknown>;
    vi.spyOn(db.notes, 'get').mockImplementationOnce((async (key: string) => {
      const before = await read(key);
      await markNoteInConflict(USER, id, row);
      return before;
    }) as unknown as typeof db.notes.get);
    await edit(id, HERE);
    expect(await statusOf(id)).toBe('conflict');
  });

  it('keeps the note from being deleted for good until a version is chosen', async () => {
    const id = await conflictedNote();
    await softDeleteNoteOffline(USER, id);
    expect(await permanentDeleteNoteOffline(USER, id)).toBe(false);
    expect(await localText(id)).toBe(HERE);
    expect(await serverText(id)).toBe(THERE);
    expect(await db.conflicts.count()).toBe(1);

    const [conflict] = await conflictsToOffer(USER, id);
    await resolveConflict(USER, conflict, 'local', keys);
    expect(await permanentDeleteNoteOffline(USER, id)).toBe(true);
    await sync();
    expect(table.has(id)).toBe(false);
    expect(await db.notes.get(id)).toBeUndefined();
    // The version that was not chosen is kept as a note of its own.
    expect(await copiesBeside(id)).toEqual([THERE]);
  });

  it('left by an older app version is opened once, by the next sync', async () => {
    const id = await conflictedNote();
    await db.conflicts.clear();
    await sync();
    expect(opened).toHaveLength(1);
    await sync();
    expect(opened).toHaveLength(1);
    expect(await localText(id)).toBe(HERE);
  });

  it('left by an older app version sends the words when the server has nothing new', async () => {
    const id = await syncedNote();
    await edit(id, HERE);
    await db.syncQueue.clear();
    await db.notes.update(id, { syncStatus: 'conflict' });
    await sync();
    expect(opened).toHaveLength(0);
    expect(await serverText(id)).toBe(HERE);
    expect(await statusOf(id)).toBe('synced');
  });

  it('left by an older app version sends an edit saved while the server was asked', async () => {
    const id = await syncedNote();
    await db.notes.update(id, { syncStatus: 'conflict' });
    srv.duringNextRead = () => edit(id, HERE);
    await sync();
    expect(await localText(id)).toBe(HERE);
    expect(await serverText(id)).toBe(HERE);
  });

  it('is raised when a create whose answer was lost was edited elsewhere meanwhile', async () => {
    const { id } = await createEncryptedNote(USER, 't', HERE, keys);
    srv.loseNextReply = true;
    await sync();
    await otherDeviceWrites(id);
    expect((await sync()).conflicts).toBe(1);
    expect(await localText(id)).toBe(HERE);

    await edit(id, '<p>more words from here</p>');
    expect((await sync()).conflicts).toBe(1);
    expect(await serverText(id)).toBe(THERE);
  });
});

describe('a choice made on the conflict screen', () => {
  it.each([
    ['local', HERE, [THERE]],
    ['server', THERE, [HERE]],
    ['both', THERE, [HERE]],
  ] as const)('%s reaches the server, and the other words are kept as a copy', async (choice, kept, copies) => {
    const id = await conflictedNote();
    expect(await resolveConflict(USER, await offered(id), choice, keys)).toBe('resolved');
    expect((await sync()).conflicts).toBe(0);

    expect(await serverText(id)).toBe(kept);
    expect(await localText(id)).toBe(kept);
    expect(await statusOf(id)).toBe('synced');
    expect(await copiesBeside(id)).toEqual(copies);
    expect(await conflictsToOffer(USER)).toEqual([]);
  });

  it('keeps both under a title of 200 characters, and the copy can be saved again', async () => {
    const id = await syncedNote();
    await otherDeviceWrites(id);
    await updateEncryptedNote(USER, id, 'x'.repeat(200), HERE, keys);
    await sync();
    const [conflict] = await conflictsToOffer(USER, id);
    await resolveConflict(USER, conflict, 'both', keys);

    const copy = (await db.notes.toArray()).find((note) => note.id !== id)!;
    const { title, content } = await decryptNote(copy.id, USER, { ciphertext: copy.encryptedPayload!, iv: copy.encryptionIv! }, keys.encryptionKey);
    expect({ title, content }).toEqual({ title: `${'x'.repeat(193)} (copy)`, content: HERE });
    await updateEncryptedNote(USER, copy.id, title, '<p>more</p>', keys);
    await sync();
    expect(await serverText(copy.id)).toBe('<p>more</p>');
  });

  it.each(['local', 'server', 'both'] as const)(
    '%s does not lose a third edit this device has not heard of',
    async (choice) => {
      const id = await conflictedNote();
      const shown = await offered(id);
      const third = '<p>third edit</p>';
      await otherDeviceWrites(id, third);
      expect(await resolveConflict(USER, shown, choice, keys)).toBe('resolved');

      const result = await sync();

      expect(await serverText(id)).toBe(third);
      if (choice === 'local') {
        // Both sides have words the other lacks: ask again.
        expect(result.conflicts).toBe(1);
        expect(await localText(id)).toBe(HERE);
      } else {
        // The reader gave this note to the other device, so its newest words are the ones.
        expect(result.conflicts).toBe(0);
        expect(await localText(id)).toBe(third);
        expect(await copiesBeside(id)).toContain(HERE);
      }
    }
  );

  it.each(['local', 'server', 'both'] as const)(
    '%s writes nothing when the other device\'s version changed since the screen opened',
    async (choice) => {
      const id = await conflictedNote();
      const shown = await offered(id);
      await otherDeviceWrites(id, '<p>third edit</p>');
      await arrivesLive(id);
      const before = await db.notes.toArray();

      expect(await resolveConflict(USER, shown, choice, keys)).toBe('changed');

      expect(await db.notes.toArray()).toEqual(before);
      expect(await db.syncQueue.count()).toBe(0);
      expect((await offered(id)).serverVersion.content_hash).toBe(table.get(id)!.content_hash);
    }
  );

  it('is asked again when this device\'s words changed in another tab', async () => {
    const id = await conflictedNote();
    const shown = await offered(id);
    await edit(id, '<p>typed in the other tab</p>');
    expect(await resolveConflict(USER, shown, 'server', keys)).toBe('changed');
    expect(await localText(id)).toBe('<p>typed in the other tab</p>');
  });

  it('for the other version keeps a pin made here after the conflict', async () => {
    const id = await conflictedNote();
    await toggleNotePinOffline(USER, id, true);
    await sync();
    await resolveConflict(USER, await offered(id), 'server', keys);
    await sync();
    expect(table.get(id)!.pinned).toBe(true);
    expect(await localText(id)).toBe(THERE);
  });

  it('is not asked again when only a pin changed, and the pin is kept', async () => {
    const id = await conflictedNote();
    const shown = await offered(id);
    serverUpdate(id, { pinned: true });
    await arrivesLive(id);
    expect(await resolveConflict(USER, shown, 'server', keys)).toBe('resolved');
    await sync();
    expect(await local(id)).toMatchObject({ pinned: true, syncStatus: 'synced' });
  });

  it('does nothing when another tab already settled the conflict', async () => {
    const id = await conflictedNote();
    const shown = await offered(id);
    await resolveConflict(USER, shown, 'local', keys);
    await sync();
    expect(await resolveConflict(USER, shown, 'server', keys)).toBe('resolved');
    expect(await localText(id)).toBe(HERE);
    expect(await copiesBeside(id)).toEqual([THERE]);
  });

  it('for the other version wins over words from here that landed late', async () => {
    const id = await conflictedNote();
    const shown = await offered(id);
    const note = await local(id);
    // A write sent before the conflict was found, whose answer was lost.
    await tick();
    serverUpdate(id, {
      encrypted_payload: note.encryptedPayload, encryption_iv: note.encryptionIv, content_hash: note.contentHash,
    });
    await db.notes.update(id, { sentContentHash: note.contentHash });
    await resolveConflict(USER, shown, 'server', keys);
    expect((await sync()).conflicts).toBe(0);
    expect(await serverText(id)).toBe(THERE);
  });
});

describe('a note deleted for good on another device while it was edited here', () => {
  it('does not come back by itself', async () => {
    const id = await deletedElsewhere();
    await sync();
    await sync();
    expect(table.has(id)).toBe(false);
    expect(await localText(id)).toBe(HERE);
    expect((await offered(id)).serverVersion.hard_deleted).toBe(true);
  });

  it.each(METADATA_CHANGES)('does not come back when it is %s here', async (_name, _startsFaded, change) => {
    const id = await deletedElsewhere();
    await sync();
    await change(id);
    await sync();
    expect(table.has(id)).toBe(false);
    expect((await offered(id)).serverVersion.hard_deleted).toBe(true);
  });

  it('does not come back when its first save never had an answer', async () => {
    const { id } = await createEncryptedNote(USER, 't', HERE, keys);
    srv.loseNextReply = true;
    await sync();
    serverDelete(id);
    expect((await deleteNoteFromServer(USER, id)).deleted).toBe(false);
    expect((await sync()).conflicts).toBe(1);
    expect(table.has(id)).toBe(false);
    expect((await offered(id)).serverVersion.hard_deleted).toBe(true);
  });

  it('stays quiet after "Not now", through more edits', async () => {
    const id = await deletedElsewhere();
    await dismissStoredConflict(USER, id);
    await edit(id, '<p>more words from here</p>');
    await sync();
    expect(opened).toHaveLength(0);
    expect(table.has(id)).toBe(false);
  });

  it('comes back when the reader restores it', async () => {
    const id = await deletedElsewhere();
    await sync();
    expect(await resolveConflict(USER, await offered(id), 'local', keys)).toBe('resolved');
    await sync();
    expect(await serverText(id)).toBe(HERE);
    expect(await statusOf(id)).toBe('synced');
  });

  it('is removed here when the reader accepts the deletion', async () => {
    const id = await deletedElsewhere();
    await sync();
    await resolveConflict(USER, await offered(id), 'server', keys);
    await sync();
    expect(await db.notes.get(id)).toBeUndefined();
    expect(await db.conflicts.count()).toBe(0);
    expect(table.has(id)).toBe(false);
  });

  it('is still rebuilt when the row is only missing and no conflict waits', async () => {
    const id = await syncedNote();
    table.delete(id);
    await edit(id, HERE);
    await sync();
    expect(await serverText(id)).toBe(HERE);
  });
});

describe('a resolution that fails after it made its copy (#211)', () => {
  /** A stored conflict, and a resolution that stops right after the copy is written. */
  async function failedAfterCopy(choice: 'local' | 'server' | 'both') {
    const id = await conflictedNote();
    const remove = vi.spyOn(db.syncQueue, 'filter').mockImplementationOnce(() => { throw new Error('disk'); });
    await expect(resolveConflict(USER, await offered(id), choice, keys)).rejects.toThrow('disk');
    remove.mockRestore();
    expect(await db.notes.count()).toBe(2);
    return id;
  }

  it.each(['local', 'server', 'both'] as const)('%s: a new page finds the copy and makes no second one', async (choice) => {
    const id = await failedAfterCopy(choice);
    // A reload: every module starts again, so only IndexedDB remembers.
    vi.resetModules();
    const fresh = await import('../hooks/useSyncEngine');
    expect(await fresh.resolveConflict(USER, await offered(id), choice, keys)).toBe('resolved');
    expect(await db.notes.count()).toBe(2);
    expect(await db.conflicts.count()).toBe(0);
  });

  it('a conflict marked again in between still knows its copy', async () => {
    const id = await failedAfterCopy('local');
    const [record] = await db.conflicts.toArray();
    await markNoteInConflict(USER, id, record.serverVersion as NoteConflictInfo['serverVersion']);
    await resolveConflict(USER, await offered(id), 'local', keys);
    expect(await db.notes.count()).toBe(2);
  });

  it('a copy the reader deleted in between is made again, as a new note', async () => {
    const id = await failedAfterCopy('local');
    const copy = (await db.notes.toArray()).find((note) => note.id !== id)!;
    await db.notes.delete(copy.id);
    await resolveConflict(USER, await offered(id), 'local', keys);
    const ids = (await db.notes.toArray()).map((note) => note.id);
    expect(ids).toHaveLength(2);
    expect(ids).not.toContain(copy.id);
  });
});
