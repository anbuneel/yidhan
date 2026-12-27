import { renderHook, waitFor } from '@testing-library/react';
import { beforeEach, expect, it, vi } from 'vitest';
import type { DerivedKeys } from '../lib/encryption';
import { createMockNote } from '../test/factories';

const mocks = vi.hoisted(() => ({ create: vi.fn(), success: vi.fn(), error: vi.fn() }));
vi.mock('react-hot-toast', () => ({ default: { success: mocks.success, error: mocks.error } }));
vi.mock('../services/encryptedNotes', () => ({ createEncryptedNote: mocks.create }));

import { useShareTargetNote } from './useShareTargetNote';

const triggerCoalescedSync = vi.fn();
const sharedData = { title: 'Shared', text: 'words', url: null };
const stable = {
  userId: 'user', sharedData, clearSharedData: vi.fn(), setNotes: vi.fn(), onNoteCreated: vi.fn(),
  onNoteTracked: vi.fn(), runInTransition: (fn: () => void) => fn(), triggerCoalescedSync,
};
const run = (keys: DerivedKeys | null = {} as DerivedKeys) =>
  renderHook(() => useShareTargetNote({ ...stable, keys }));

beforeEach(() => { vi.clearAllMocks(); });

it('asks for a sync once the shared note is stored', async () => {
  mocks.create.mockResolvedValue(createMockNote({ id: 'n' }));
  run();
  await waitFor(() => expect(mocks.success).toHaveBeenCalled());
  expect(triggerCoalescedSync).toHaveBeenCalledOnce();
});

it('asks for none when the note is not stored, or the vault is locked', async () => {
  run(null);
  expect(mocks.create).not.toHaveBeenCalled();
  vi.spyOn(console, 'error').mockImplementation(() => {});
  mocks.create.mockRejectedValue(new Error('IndexedDB write failed'));
  const { unmount } = run();
  await waitFor(() => expect(mocks.error).toHaveBeenCalled());
  unmount();
  expect(triggerCoalescedSync).not.toHaveBeenCalled();
});
