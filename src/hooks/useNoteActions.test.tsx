import { describe, it, expect, vi } from 'vitest';
import { renderHook } from '@testing-library/react';
import { useNoteActions, type UseNoteActionsOptions } from './useNoteActions';
import { UnreadableNoteSaveError, VaultLockedSaveError } from '../utils/saveErrors';
import { createMockNote } from '../test/factories';
import type { DerivedKeys } from '../lib/encryption';

const updateEncryptedNote = vi.hoisted(() => vi.fn());
vi.mock('../services/encryptedNotes', () => ({ updateEncryptedNote }));
vi.mock('../services/offlineNotes', () => ({
  softDeleteNoteOffline: vi.fn(),
  restoreNoteOffline: vi.fn(),
  toggleNotePinOffline: vi.fn(),
}));

describe('useNoteActions', () => {
  it('fails closed when an older render\'s save runs after the vault locked (issue #288)', async () => {
    const note = createMockNote({ id: 'note-a' });
    const options: UseNoteActionsOptions = {
      userId: 'user-1',
      keys: {} as DerivedKeys,
      notesRef: { current: [note] },
      setNotes: vi.fn(),
      refreshFadedNotesCount: vi.fn(),
      openNoteIdRef: { current: null },
      onOpenNoteClosed: vi.fn(),
      triggerCoalescedSync: vi.fn(),
      applyOptimistic: (_update, write) => write(),
    };
    const { result, rerender } = renderHook((props: UseNoteActionsOptions) => useNoteActions(props), {
      initialProps: options,
    });
    // An Editor unmounting as the vault locks still holds this callback.
    const saveFromEarlierRender = result.current.handleNoteUpdate;
    rerender({ ...options, keys: null });

    await expect(saveFromEarlierRender({ ...note, title: 'After lock' })).rejects.toBeInstanceOf(VaultLockedSaveError);
    expect(updateEncryptedNote).not.toHaveBeenCalled();
  });

  it('refuses to save over a note this device cannot open, with a reason to show', async () => {
    const note = { ...createMockNote({ id: 'note-a' }), decryptionFailed: true };
    const { result } = renderHook(() => useNoteActions({
      userId: 'user-1',
      keys: {} as DerivedKeys,
      notesRef: { current: [note] },
      setNotes: vi.fn(),
      refreshFadedNotesCount: vi.fn(),
      openNoteIdRef: { current: null },
      onOpenNoteClosed: vi.fn(),
      triggerCoalescedSync: vi.fn(),
      applyOptimistic: (_update, write) => write(),
    }));
    await expect(result.current.handleNoteUpdate({ ...note, title: 'x' })).rejects.toBeInstanceOf(UnreadableNoteSaveError);
    expect(updateEncryptedNote).not.toHaveBeenCalled();
  });

  it('keeps handleNoteUpdate referentially stable across notes updates', () => {
    const initialNote = createMockNote({ id: 'note-1', title: 'v0' });
    const notesRef = { current: [initialNote] };
    const baseOptions: UseNoteActionsOptions = {
      userId: 'user-1',
      keys: {} as DerivedKeys,
      notesRef,
      setNotes: vi.fn(),
      refreshFadedNotesCount: vi.fn(),
      openNoteIdRef: { current: null },
      onOpenNoteClosed: vi.fn(),
      triggerCoalescedSync: vi.fn(),
      applyOptimistic: (_update, write) => write(),
    };

    const { result, rerender } = renderHook((props: UseNoteActionsOptions) => useNoteActions(props), {
      initialProps: baseOptions,
    });

    const seen = new Set([result.current.handleNoteUpdate]);
    for (let i = 1; i <= 10; i += 1) {
      notesRef.current = [createMockNote({ id: 'note-1', title: `v${i}` })];
      rerender({ ...baseOptions });
      seen.add(result.current.handleNoteUpdate);
    }

    expect(seen.size).toBe(1);
  });

  it('rolls back to the latest note in notesRef when a save fails', async () => {
    const errorSpy = vi.spyOn(console, 'error').mockImplementation(() => {});
    try {
      const initialNote = createMockNote({ id: 'note-1', title: 'v0' });
      const latestSavedNote = createMockNote({ id: 'note-1', title: 'v1' });
      const notesRef = { current: [initialNote] };
      let currentNotes = [latestSavedNote];
      const setNotes = vi.fn((updater) => {
        currentNotes = typeof updater === 'function' ? updater(currentNotes) : updater;
      });
      updateEncryptedNote.mockRejectedValueOnce(new Error('IndexedDB write failed'));

      const { result } = renderHook(() => useNoteActions({
        userId: 'user-1',
        keys: {} as DerivedKeys,
        notesRef,
        setNotes,
        refreshFadedNotesCount: vi.fn(),
        openNoteIdRef: { current: null },
        onOpenNoteClosed: vi.fn(),
        triggerCoalescedSync: vi.fn(),
        applyOptimistic: (update, write) => {
          currentNotes = update(currentNotes);
          return write();
        },
      }));

      notesRef.current = [latestSavedNote];
      await expect(result.current.handleNoteUpdate({ ...latestSavedNote, title: 'v2' })).rejects.toThrow(
        'IndexedDB write failed'
      );
      expect(currentNotes).toEqual([latestSavedNote]);
    } finally {
      errorSpy.mockRestore();
    }
  });
});
