/** An import asks for a sync when it may have stored something, and not otherwise. */
import { act, renderHook } from '@testing-library/react';
import { beforeEach, expect, it, vi } from 'vitest';
import type { DerivedKeys } from '../lib/encryption';
import { ValidationError } from '../utils/exportImport';

const importFile = vi.hoisted(() => vi.fn());
vi.mock('react-hot-toast', () => ({ default: Object.assign(vi.fn(), { success: vi.fn(), error: vi.fn() }) }));
vi.mock('../utils/importFile', () => ({ importFile }));

import { useImport } from './useImport';

const triggerCoalescedSync = vi.fn();
async function run(keys: DerivedKeys | null = {} as DerivedKeys, name = 'note.md') {
  const { result } = renderHook(() => useImport({
    userId: 'user', keys, notes: [], tags: [], setTags: vi.fn(), reloadFromStorage: vi.fn(), triggerCoalescedSync,
  }));
  await act(() => result.current.handleImportFile(new File(['# A note'], name)));
}

beforeEach(() => {
  vi.resetAllMocks();
  vi.spyOn(console, 'error').mockImplementation(() => {});
});

it('asks for one after an import', async () => {
  await run();
  expect(importFile).toHaveBeenCalledOnce();
  expect(triggerCoalescedSync).toHaveBeenCalledOnce();
});

it('asks for one when an import stops part-way: what it stored is queued', async () => {
  importFile.mockRejectedValue(new Error('disk full'));
  await run();
  expect(triggerCoalescedSync).toHaveBeenCalledOnce();
});

it('asks for none when the file is refused, the vault is locked, or a backup waits for its passphrase', async () => {
  importFile.mockRejectedValue(new ValidationError('not a backup'));
  await run();
  expect(importFile).toHaveBeenCalledOnce();
  await run(null);
  await run({} as DerivedKeys, 'notes.yidhan');
  expect(importFile).toHaveBeenCalledOnce();
  expect(triggerCoalescedSync).not.toHaveBeenCalled();
});
