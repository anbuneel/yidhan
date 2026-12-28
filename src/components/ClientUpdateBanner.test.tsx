import { Suspense, lazy } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { fireEvent, render, renderHook, screen, waitFor } from '@testing-library/react';
import { ClientUpdateBanner } from './ClientUpdateBanner';
import { SafeNoticeBoundary } from './SafeNoticeBoundary';
import { useLockAfterSaving } from '../hooks/useLockAfterSaving';
import { heldSaves } from '../stores/heldSaves';

afterEach(() => {
  heldSaves.close();
});

describe('ClientUpdateBanner', () => {
  it('awaits guarded onReload and disables actions while saving', async () => {
    let finish!: () => void;
    const onReload = vi.fn(() => new Promise<void>((resolve) => { finish = resolve; }));
    const onRecheck = vi.fn();

    render(<ClientUpdateBanner onRecheck={onRecheck} isChecking={false} onReload={onReload} />);

    fireEvent.click(screen.getByRole('button', { name: 'Reload to update' }));
    expect(onReload).toHaveBeenCalledOnce();
    expect(screen.getByRole('button', { name: 'Saving…' })).toBeDisabled();
    expect(screen.getByRole('button', { name: 'Check again' })).toBeDisabled();

    finish();
    await waitFor(() => {
      expect(screen.getByRole('button', { name: 'Reload to update' })).not.toBeDisabled();
    });
  });

  it('calls onRecheck when Check again is clicked', () => {
    const onRecheck = vi.fn();
    render(<ClientUpdateBanner onRecheck={onRecheck} isChecking={false} onReload={vi.fn()} />);

    fireEvent.click(screen.getByRole('button', { name: 'Check again' }));
    expect(onRecheck).toHaveBeenCalledOnce();
  });
});

describe('saveBeforeReload', () => {
  it('refuses reload when an open editor flush fails or held saves remain', async () => {
    heldSaves.open();
    const { result } = renderHook(() => useLockAfterSaving(vi.fn()));
    result.current.retryHeldSavesRef.current = vi.fn().mockResolvedValue(true);

    // Failed editor flush blocks reload.
    const unregisterFailed = heldSaves.registerFlusher(vi.fn().mockResolvedValue(false));
    await expect(result.current.saveBeforeReload()).resolves.toBe(false);
    unregisterFailed();

    // Held save still in memory blocks reload.
    heldSaves.hold(
      {
        key: 'ed-1',
        noteId: 'n-1',
        title: 'Held',
        content: '<p>unsaved</p>',
        baseTitle: '',
        baseContent: '',
        attemptedAt: Date.now(),
        detail: 'error',
      },
      heldSaves.session()
    );
    await expect(result.current.saveBeforeReload()).resolves.toBe(false);

    // Once held save is released and open editor flushes cleanly, reload is allowed.
    heldSaves.release('ed-1');
    const flushOk = vi.fn().mockResolvedValue(true);
    const unregisterOk = heldSaves.registerFlusher(flushOk);
    await expect(result.current.saveBeforeReload()).resolves.toBe(true);
    expect(flushOk).toHaveBeenCalledOnce();
    unregisterOk();
  });
});

describe('SafeNoticeBoundary', () => {
  it('catches rejected lazy notice chunks locally without unmounting sibling editor content', async () => {
    const consoleError = vi.spyOn(console, 'error').mockImplementation(() => {});
    const BrokenNotice = lazy(() => Promise.reject(new Error('Failed to fetch dynamically imported module')));
    const onReload = vi.fn();

    try {
      render(
        <div>
          <SafeNoticeBoundary
            fallback={<button type="button" onClick={onReload}>Reload safely</button>}
          >
            <Suspense fallback={null}>
              <BrokenNotice />
            </Suspense>
          </SafeNoticeBoundary>
          <p>Active editor draft</p>
        </div>
      );

      const fallbackButton = await screen.findByRole('button', { name: 'Reload safely' });
      expect(fallbackButton).toBeInTheDocument();
      expect(screen.getByText('Active editor draft')).toBeInTheDocument();

      fireEvent.click(fallbackButton);
      expect(onReload).toHaveBeenCalledOnce();
    } finally {
      consoleError.mockRestore();
    }
  });
});
