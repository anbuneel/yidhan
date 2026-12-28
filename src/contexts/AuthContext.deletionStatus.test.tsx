/**
 * The account-deletion status after sign-in. If it cannot be read, nothing tells the
 * reader that the account is still going to be deleted, so the read is tried again.
 */
import { act, render, screen } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { DbAccountDeletionRequest } from '../types/database';
import { useAuth } from './authState';
import { AuthProvider } from './AuthContext';
import { fetchAccountDeletionRequest } from '../services/accountDeletion';

const auth = vi.hoisted(() => ({ emit: (() => {}) as (event: string, session: unknown) => void }));
vi.mock('../lib/supabase', () => ({
  supabase: {
    auth: {
      getSession: async () => ({ data: { session: null } }),
      onAuthStateChange: (callback: typeof auth.emit) => {
        auth.emit = callback;
        return { data: { subscription: { unsubscribe: () => {} } } };
      },
    },
  },
}));
vi.mock('../services/offlineNotes', () => ({
  hydrateFromServer: vi.fn(async () => {}),
  clearOfflineData: vi.fn(async () => {}),
  closeOfflineData: vi.fn(),
  hasUnsentOfflineWork: vi.fn(async () => false),
  needsHydration: vi.fn(async () => false),
}));
vi.mock('../services/syncEngine', () => ({ clearSyncState: vi.fn() }));
vi.mock('../services/accountDeletion', async (importOriginal) => ({
  ...(await importOriginal<typeof import('../services/accountDeletion')>()),
  fetchAccountDeletionRequest: vi.fn(),
}));

const read = vi.mocked(fetchAccountDeletionRequest);
const failed = { request: null, error: new Error('down') };
const none = { request: null, error: null };
const pending = {
  request: {
    status: 'pending',
    cancelled_at: null,
    release_at: '2099-01-01T00:00:00Z',
  } as DbAccountDeletionRequest,
  error: null,
};

function Probe() {
  const { isDeparting } = useAuth();
  return <p>{isDeparting ? 'departing' : 'staying'}</p>;
}

const signIn = (id: string) => act(async () => { auth.emit('SIGNED_IN', { access_token: id, user: { id } }); });
const wait = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms); });

beforeEach(() => {
  vi.useFakeTimers();
  read.mockReset().mockResolvedValue(failed);
  vi.spyOn(console, 'warn').mockImplementation(() => {});
});

afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
});

async function start() {
  const view = render(<AuthProvider><Probe /></AuthProvider>);
  await act(async () => {}); // the first getSession answer, before anyone signs in
  await signIn('user-1');
  return view;
}

describe('account deletion status', () => {
  it('is read again after a failure, until one read succeeds', async () => {
    read.mockResolvedValueOnce(failed).mockRejectedValueOnce(new Error('network')).mockResolvedValue(pending);
    await start();
    expect(screen.getByText('staying')).toBeInTheDocument();

    await wait(60_000);
    expect(screen.getByText('departing')).toBeInTheDocument();

    await wait(60 * 60_000);
    expect(read).toHaveBeenCalledTimes(3);
  });

  it.each<[string, () => void]>([
    ['the connection is back', () => window.dispatchEvent(new Event('online'))],
    ['the window has focus', () => window.dispatchEvent(new Event('focus'))],
    ['the page shows again', () => document.dispatchEvent(new Event('visibilitychange'))],
  ])('is read at once when %s', async (_name, event) => {
    await start();
    read.mockResolvedValue(pending);
    await act(async () => event());
    expect(screen.getByText('departing')).toBeInTheDocument();
    expect(read).toHaveBeenCalledTimes(2);
  });

  it('keeps trying, but slowly, while the server stays down', async () => {
    await start();
    await wait(60 * 60_000);
    const calls = read.mock.calls.length;
    expect(calls).toBeGreaterThan(5);
    expect(calls).toBeLessThan(25);
  });

  it('is read once when the first read succeeds', async () => {
    read.mockResolvedValue(none);
    await start();
    await act(async () => { window.dispatchEvent(new Event('focus')); });
    await wait(60 * 60_000);
    expect(read).toHaveBeenCalledOnce();
  });

  it('does not start a second read while one is running', async () => {
    read.mockReturnValue(new Promise(() => {}));
    await start();
    await act(async () => { window.dispatchEvent(new Event('focus')); });
    expect(read).toHaveBeenCalledOnce();
  });

  it('stops at sign-out, and a late answer does not reach the next user', async () => {
    let answer!: (result: typeof pending) => void;
    read.mockReturnValueOnce(new Promise((resolve) => { answer = resolve; })).mockResolvedValue(none);
    await start();
    await signIn('user-2');
    await act(async () => answer(pending));
    expect(screen.getByText('staying')).toBeInTheDocument();

    read.mockReset().mockResolvedValue(failed);
    await act(async () => { auth.emit('SIGNED_OUT', null); });
    await act(async () => { window.dispatchEvent(new Event('online')); });
    await wait(60 * 60_000);
    expect(read).not.toHaveBeenCalled();
  });
});
