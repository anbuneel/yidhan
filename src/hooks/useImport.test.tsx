import { act, renderHook, waitFor } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import type { DerivedKeys } from '../lib/encryption';

const toastError = vi.hoisted(() => vi.fn());
vi.mock('react-hot-toast', () => ({
  default: Object.assign(vi.fn(), { success: vi.fn(), error: toastError }),
}));
// Import, export and backup code load through loadOnDemand, which retries a chunk
// error once (src/utils/loadOnDemand.test.ts covers that). Here it has already given
// up: the URL went stale after an app update, so every load rejects. These tests check
// what the hook tells the reader then, and that it loads nothing it does not need.
const loadOnDemand = vi.hoisted(() => vi.fn(() =>
  Promise.reject(new Error('Failed to fetch dynamically imported module: /assets/stale.js'))
));
vi.mock('../utils/loadOnDemand', () => ({ loadOnDemand }));

import { useImport } from './useImport';

describe('useImport when the import code cannot load', () => {
  it('says the import could not load, not that the file is bad', async () => {
    const reloadFromStorage = vi.fn();
    const { result } = renderHook(() => useImport({
      userId: 'user-1', keys: {} as DerivedKeys, notes: [], tags: [],
      setTags: vi.fn(), reloadFromStorage,
    }));

    await act(async () => {
      await result.current.handleImportFile(new File(['# A note'], 'note.md'));
    });

    expect(toastError).toHaveBeenCalledWith('Import could not load. Reload the page and try again.');
    expect(toastError).not.toHaveBeenCalledWith('Failed to import file. Please check the file format.');
    expect(reloadFromStorage).not.toHaveBeenCalled();
    expect(result.current.importProgress).toBeNull();
  });

  const hook = () => renderHook(() => useImport({
    userId: 'user-1', keys: {} as DerivedKeys, notes: [], tags: [],
    setTags: vi.fn(), reloadFromStorage: vi.fn(),
  }));

  it('says the export could not load, for JSON and for Markdown', async () => {
    const { result } = hook();
    toastError.mockClear();
    act(() => result.current.handleExportJSON());
    await waitFor(() => expect(toastError).toHaveBeenCalledWith('Export could not load. Reload the page and try again.'));
    toastError.mockClear();
    act(() => result.current.handleExportMarkdown());
    await waitFor(() => expect(toastError).toHaveBeenCalledWith('Export could not load. Reload the page and try again.'));
  });

  it('asks for a backup passphrase without loading code, then says the backup code could not load', async () => {
    const { result } = hook();
    loadOnDemand.mockClear();
    await act(async () => {
      await result.current.handleImportFile(new File(['{}'], 'notes.yidhan'));
    });
    expect(result.current.backupRestore.pendingFile?.name).toBe('notes.yidhan');
    expect(loadOnDemand).not.toHaveBeenCalled();

    act(() => result.current.backupRestore.onSubmit('a long passphrase'));
    await waitFor(() => expect(result.current.backupRestore.error).toBe(
      'The backup code could not load. Reload the page and try again.'
    ));
    expect(result.current.backupRestore.isBusy).toBe(false);
  });

  /** The backup code loads, and opening the file throws `error`. */
  async function openBackupThatThrows(
    error: Error | ((classes: { BackupFormatError: new (m: string) => Error }) => Error)
  ) {
    const { result } = hook();
    await act(async () => {
      await result.current.handleImportFile(new File(['{}'], 'notes.yidhan'));
    });
    class BackupFormatError extends Error {}
    class BackupPassphraseError extends Error {}
    loadOnDemand
      .mockImplementationOnce(() => Promise.resolve({
        openEncryptedBackup: () =>
          Promise.reject(typeof error === 'function' ? error({ BackupFormatError }) : error),
        BackupFormatError,
        BackupPassphraseError,
      }) as never)
      .mockImplementationOnce(() => Promise.resolve({ readFileAsText: async () => '{}' }) as never);
    const consoleSpy = vi.spyOn(console, 'error').mockImplementation(() => {});
    act(() => result.current.backupRestore.onSubmit('a long passphrase'));
    await waitFor(() => expect(result.current.backupRestore.isBusy).toBe(false));
    consoleSpy.mockRestore();
    return result;
  }

  it('says what a malformed key-derivation result means, instead of a bare failure', async () => {
    const { KdfResultError } = await import('../lib/argon2');
    const result = await openBackupThatThrows(new KdfResultError());
    expect(result.current.backupRestore.error).toBe(new KdfResultError().message);
  });

  it('shows the damaged-file message when the backup is refused as damaged', async () => {
    const message = 'This backup file looks incomplete or damaged. (memorySize is out of range)';
    const result = await openBackupThatThrows(({ BackupFormatError }) => new BackupFormatError(message));
    expect(result.current.backupRestore.error).toBe(message);
  });

  it('shows nothing when a lock cancelled the derivation', async () => {
    const { KdfCancelledError } = await import('../lib/argon2');
    const result = await openBackupThatThrows(new KdfCancelledError());
    expect(result.current.backupRestore.error).toBeNull();
  });

  it('turns away an oversized file before loading any code', async () => {
    const { result } = hook();
    toastError.mockClear();
    loadOnDemand.mockClear();
    const big = new File(['x'], 'big.json');
    Object.defineProperty(big, 'size', { value: 11 * 1024 * 1024 });
    await act(async () => {
      await result.current.handleImportFile(big);
    });
    expect(toastError).toHaveBeenCalledWith('File too large. Maximum size is 10MB.');
    expect(loadOnDemand).not.toHaveBeenCalled();
  });
});
