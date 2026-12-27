/** Delete all, over the real offline store: what it leaves for the next sync to send. */
import 'fake-indexeddb/auto';
import { act, renderHook, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({ success: vi.fn(), error: vi.fn() }));
vi.mock('react-hot-toast', () => ({ default: { success: mocks.success, error: mocks.error } }));
vi.mock('../lib/supabase', () => {
  const query = { delete: () => query, not: () => Promise.resolve({ error: null }) };
  return { supabase: { from: () => query }, fetchAllPaginated: vi.fn() };
});
vi.mock('../services/encryptedNotes', async () => {
  const { fetchFadedNotesOffline } = await import('../services/offlineNotes');
  return { fetchDecryptedFadedNotes: fetchFadedNotesOffline };
});

import { getOfflineDb } from '../lib/offlineDb';
import type { DerivedKeys } from '../lib/encryption';
import { deletedServerVersion, markNoteInConflict, storedConflict } from '../services/noteConflicts';
import { softDeleteNoteOffline } from '../services/offlineNotes';
import { seedOfflineNote } from '../test/seedOfflineNote';
import { useFadedNotes } from './useFadedNotes';

const USER = 'faded-notes-user';
const db = () => getOfflineDb(USER);
const keys = {} as DerivedKeys;
const triggerCoalescedSync = vi.fn();
const offerConflicts = vi.fn(async () => true);

beforeEach(async () => {
  vi.clearAllMocks();
  await Promise.all([db().notes.clear(), db().noteTags.clear(), db().syncQueue.clear(), db().conflicts.clear()]);
});
afterEach(() => { vi.restoreAllMocks(); });

async function fade(title: string) {
  const { id } = await seedOfflineNote(USER, title, `<p>${title}</p>`);
  await db().syncQueue.clear(); // Its create has been sent.
  return id;
}

async function openFaded(count: number) {
  const { result } = renderHook(() => useFadedNotes({
    userId: USER, keys, isViewingFaded: true, setNotes: vi.fn(),
    refreshFadedNotesCount: vi.fn(async () => {}), triggerCoalescedSync, offerConflicts,
  }));
  await waitFor(() => expect(result.current.fadedNotes).toHaveLength(count));
  return result;
}

const queued = async () => (await db().syncQueue.toArray()).map((entry) => `${entry.operation} ${entry.entityId}`);

it('queues a delete for a note whose fade has not reached the server', async () => {
  const kept = await fade('kept');
  const faded = await fade('faded');
  await softDeleteNoteOffline(USER, faded);
  const result = await openFaded(1);

  await act(() => result.current.handleEmptyFadedNotes());

  expect(await queued()).toEqual([`delete ${faded}`]);
  expect((await db().notes.toArray()).map((note) => note.id)).toEqual([kept]);
  expect(result.current.fadedNotes).toEqual([]);
  expect(triggerCoalescedSync).toHaveBeenCalledOnce();
  expect(mocks.success).toHaveBeenCalledWith('All faded notes deleted');
});

it('leaves a just-restored note alone, restored here or on another device', async () => {
  const here = await fade('here');
  const elsewhere = await fade('elsewhere');
  const faded = await fade('faded');
  for (const id of [here, elsewhere, faded]) await softDeleteNoteOffline(USER, id);
  const result = await openFaded(3);
  await act(() => result.current.handleRestoreNote(here));
  await db().notes.update(elsewhere, { deletedAt: null });

  await act(() => result.current.handleEmptyFadedNotes());

  expect(await queued()).toContain(`restore ${here}`);
  expect((await queued()).filter((entry) => entry.startsWith('delete'))).toEqual([`delete ${faded}`]);
  expect((await db().notes.toArray()).map((note) => note.id).sort()).toEqual([here, elsewhere].sort());
});

it('keeps showing what it could not delete, and says so', async () => {
  for (const title of ['one', 'two']) await softDeleteNoteOffline(USER, await fade(title));
  const result = await openFaded(2);
  vi.spyOn(console, 'error').mockImplementation(() => {});
  const last = result.current.fadedNotes[1].id;
  const realDelete = db().notes.delete.bind(db().notes);
  vi.spyOn(db().notes, 'delete').mockImplementation((id) => {
    if (id === last) throw new Error('disk full');
    return realDelete(id);
  });

  await act(() => result.current.handleEmptyFadedNotes());

  expect(result.current.fadedNotes.map((note) => note.id)).toEqual([last]);
  expect(mocks.error).toHaveBeenCalledWith('Failed to empty faded notes');
  // The first delete is queued, so it is sent.
  expect(triggerCoalescedSync).toHaveBeenCalledOnce();
  expect(mocks.success).not.toHaveBeenCalled();
});

describe('a faded note in conflict', () => {
  /** Another device wrote the note too, and the reader has not chosen a version. */
  async function conflict(id: string) {
    await markNoteInConflict(USER, id, { ...deletedServerVersion((await db().notes.get(id))!), hard_deleted: true });
  }
  async function fadeInto(title: string) {
    const id = await fade(title);
    await softDeleteNoteOffline(USER, id);
    await db().syncQueue.clear();
    return id;
  }
  /** Both versions are still here, and nothing is on its way to delete the other one. */
  async function expectKept(id: string) {
    expect((await db().notes.get(id))?.syncStatus).toBe('conflict');
    expect(await storedConflict(USER, id)).toBeDefined();
    expect(await queued()).not.toContain(`delete ${id}`);
  }

  it('is not deleted for good: its conflict opens', async () => {
    const id = await fadeInto('both');
    const result = await openFaded(1);
    // Found after the list was loaded.
    await conflict(id);

    await act(() => result.current.handlePermanentDelete(id));

    await expectKept(id);
    expect(result.current.fadedNotes).toHaveLength(1);
    expect(triggerCoalescedSync).not.toHaveBeenCalled();
    expect(offerConflicts).toHaveBeenCalledExactlyOnceWith(id);
    expect(mocks.success).not.toHaveBeenCalled();
    expect(mocks.error).not.toHaveBeenCalled();
  });

  it('says why when its conflict cannot open', async () => {
    const id = await fadeInto('both');
    await conflict(id);
    const result = await openFaded(1);
    offerConflicts.mockResolvedValueOnce(false);

    await act(() => result.current.handlePermanentDelete(id));

    await expectKept(id);
    expect(mocks.error).toHaveBeenCalledWith('This note changed on two devices. Choose a version before you delete it.');
  });

  it('stays after Delete all, which deletes the others and opens the first conflict', async () => {
    const ids = [await fadeInto('one'), await fadeInto('two'), await fadeInto('three'), await fadeInto('four')];
    const result = await openFaded(4);
    const shown = result.current.fadedNotes.map((note) => note.id);
    await conflict(shown[1]);
    await conflict(shown[2]);

    await act(() => result.current.handleEmptyFadedNotes());

    await expectKept(shown[1]);
    await expectKept(shown[2]);
    expect((await queued()).sort()).toEqual([`delete ${shown[0]}`, `delete ${shown[3]}`].sort());
    expect(result.current.fadedNotes.map((note) => note.id)).toEqual([shown[1], shown[2]]);
    expect(offerConflicts).toHaveBeenCalledExactlyOnceWith(shown[1]);
    expect(triggerCoalescedSync).toHaveBeenCalledOnce();
    expect(mocks.success).not.toHaveBeenCalled();
    expect(await db().notes.count()).toBe(ids.length - 2);
  });

  it('is deleted as before once a version is chosen', async () => {
    const id = await fadeInto('both');
    await conflict(id);
    const result = await openFaded(1);
    await db().conflicts.clear();
    await db().notes.update(id, { syncStatus: 'pending' });

    await act(() => result.current.handlePermanentDelete(id));

    expect(await db().notes.get(id)).toBeUndefined();
    expect(await queued()).toEqual([`delete ${id}`]);
    expect(offerConflicts).not.toHaveBeenCalled();
    expect(mocks.success).toHaveBeenCalledWith('Note permanently deleted');
  });

  it('shows what the choice left, with no loading screen', async () => {
    const restored = await fadeInto('restored');
    const changed = await fadeInto('changed');
    const result = await openFaded(2);
    await db().notes.update(restored, { deletedAt: null });

    let reload!: Promise<void>;
    act(() => { reload = result.current.reloadFadedNotes(); });
    expect(result.current.fadedNotesLoading).toBe(false);
    await act(() => reload);

    expect(result.current.fadedNotes.map((note) => note.id)).toEqual([changed]);
  });
});

it('deletes a note with unsent words that is not in conflict, as before', async () => {
  const id = await fade('unsent');
  await softDeleteNoteOffline(USER, id);
  const result = await openFaded(1);
  expect((await db().notes.get(id))?.syncStatus).toBe('pending');

  await act(() => result.current.handlePermanentDelete(id));

  expect(await db().notes.get(id)).toBeUndefined();
  expect(await queued()).toEqual([`delete ${id}`]);
  expect(offerConflicts).not.toHaveBeenCalled();
});

describe('a sync after a change', () => {
  async function openOne() {
    const id = await fade('one');
    await softDeleteNoteOffline(USER, id);
    return { id, result: await openFaded(1) };
  }

  it('is asked for by a restore', async () => {
    const { id, result } = await openOne();
    await act(() => result.current.handleRestoreNote(id));
    expect(triggerCoalescedSync).toHaveBeenCalledOnce();
  });

  it('is asked for by a delete for good', async () => {
    const { id, result } = await openOne();
    await act(() => result.current.handlePermanentDelete(id));
    expect(triggerCoalescedSync).toHaveBeenCalledOnce();
  });

  it('is not asked for by a restore or a delete that fails', async () => {
    const { id, result } = await openOne();
    vi.spyOn(console, 'error').mockImplementation(() => {});
    vi.spyOn(db().syncQueue, 'add').mockImplementation(() => { throw new Error('disk full'); });
    await act(() => result.current.handleRestoreNote(id));
    await act(() => result.current.handlePermanentDelete(id));
    expect(mocks.error).toHaveBeenCalledTimes(2);
    expect(triggerCoalescedSync).not.toHaveBeenCalled();
  });

  it('is not asked for by Delete all when every note was restored elsewhere', async () => {
    const { id, result } = await openOne();
    await db().notes.update(id, { deletedAt: null });
    await act(() => result.current.handleEmptyFadedNotes());
    expect(triggerCoalescedSync).not.toHaveBeenCalled();
  });
});
