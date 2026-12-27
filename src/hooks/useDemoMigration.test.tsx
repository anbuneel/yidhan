import { renderHook, waitFor } from '@testing-library/react';
import { beforeEach, expect, it, vi } from 'vitest';
import type { DerivedKeys } from '../lib/encryption';
import { createMockNote } from '../test/factories';

const mocks = vi.hoisted(() => ({ migrate: vi.fn(), create: vi.fn(), success: vi.fn(), error: vi.fn() }));
vi.mock('react-hot-toast', () => ({ default: { success: mocks.success, error: mocks.error } }));
vi.mock('../services/demoMigration', () => ({ migrateDemoToAccount: mocks.migrate }));
vi.mock('../services/encryptedNotes', () => ({ createEncryptedNote: mocks.create }));

import {
  DEMO_CONTENT_STORAGE_KEY,
} from '../services/demoStorage';
import {
  createDemoNote,
} from '../services/demoEdits';
import { useDemoMigration } from './useDemoMigration';

const keys = {} as DerivedKeys;
const setNotes = vi.fn();
const triggerCoalescedSync = vi.fn();
const run = () => renderHook(() => useDemoMigration({
  userId: 'u', keys, isHydrating: false, setNotes, setTags: vi.fn(), onNoteCreated: vi.fn(), triggerCoalescedSync,
}));

beforeEach(() => { vi.clearAllMocks(); localStorage.clear(); });

it('says how many notes stayed behind, beside how many moved', async () => {
  createDemoNote({ title: 'a', content: '', pinned: false, tagIds: [] });
  mocks.migrate.mockResolvedValue({ migratedNotes: [createMockNote({ id: 'n' })], newTags: [], failedCount: 2 });
  run();
  await waitFor(() => expect(mocks.error).toHaveBeenCalledWith(expect.stringMatching(/^Practice notes not moved: 2\./)));
  expect(mocks.success).toHaveBeenCalledWith('Your demo note has been migrated!');
  expect(setNotes).toHaveBeenCalledOnce();
  expect(triggerCoalescedSync).toHaveBeenCalledOnce();
});

it('claims no success when nothing moved', async () => {
  createDemoNote({ title: 'a', content: '', pinned: false, tagIds: [] });
  mocks.migrate.mockResolvedValue({ migratedNotes: [], newTags: [], failedCount: 1 });
  run();
  await waitFor(() => expect(mocks.error).toHaveBeenCalledWith(expect.stringMatching(/^Practice notes not moved: 1\./)));
  expect(mocks.success).not.toHaveBeenCalled();
  expect(triggerCoalescedSync).not.toHaveBeenCalled();
});

it('keeps an old landing draft as typed', async () => {
  localStorage.setItem(DEMO_CONTENT_STORAGE_KEY, 'Tom & Jerry, a <b and c> d\n1 < 2');
  mocks.create.mockResolvedValue(createMockNote({ id: 'n' }));
  run();
  await waitFor(() => expect(mocks.create).toHaveBeenCalled());
  expect(mocks.create.mock.calls[0][2]).toBe('<p>Tom &amp; Jerry, a &lt;b and c&gt; d</p><p>1 &lt; 2</p>');
  await waitFor(() => expect(triggerCoalescedSync).toHaveBeenCalledOnce());
});

it('asks for no sync when the landing draft is not stored', async () => {
  localStorage.setItem(DEMO_CONTENT_STORAGE_KEY, 'A draft');
  const consoleError = vi.spyOn(console, 'error').mockImplementation(() => {});
  mocks.create.mockRejectedValue(new Error('IndexedDB write failed'));
  run();
  await waitFor(() => expect(consoleError).toHaveBeenCalled());
  expect(triggerCoalescedSync).not.toHaveBeenCalled();
  consoleError.mockRestore();
});
