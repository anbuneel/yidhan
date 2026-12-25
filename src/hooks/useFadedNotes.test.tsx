/** Delete all, over the real offline store: what it leaves for the next sync to send. */
import 'fake-indexeddb/auto';
import { act, renderHook, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';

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
import { softDeleteNoteOffline } from '../services/offlineNotes';
import { seedOfflineNote } from '../test/seedOfflineNote';
import { useFadedNotes } from './useFadedNotes';

const USER = 'faded-notes-user';
const db = () => getOfflineDb(USER);
const keys = {} as DerivedKeys;
const triggerCoalescedSync = vi.fn();

beforeEach(async () => {
  vi.clearAllMocks();
  await Promise.all([db().notes.clear(), db().noteTags.clear(), db().syncQueue.clear()]);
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
    refreshFadedNotesCount: vi.fn(async () => {}), triggerCoalescedSync,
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
  expect(mocks.success).not.toHaveBeenCalled();
});
