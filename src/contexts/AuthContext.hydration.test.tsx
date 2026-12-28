/**
 * The first download against the app's 10-second wait for it (#493). What the download may
 * write is tested in `offlineNotes.hydration.test.ts`; here it is only held, and let go.
 */
import { useLayoutEffect } from 'react';
import { act, render } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { Session } from '@supabase/supabase-js';
import { useAuth } from './authState';
import { AuthProvider } from './AuthContext';
import { clearOfflineData, hydrateFromServer, needsHydration } from '../services/offlineNotes';

const auth = vi.hoisted(() => ({ change: (() => {}) as (event: string, session: unknown) => void }));
vi.mock('../lib/supabase', () => ({
  supabase: {
    auth: {
      getSession: () => new Promise(() => {}),
      onAuthStateChange: (handler: typeof auth.change) => {
        auth.change = handler;
        return { data: { subscription: { unsubscribe: () => {} } } };
      },
    },
  },
}));
vi.mock('../services/offlineNotes', () => ({
  hydrateFromServer: vi.fn(), clearOfflineData: vi.fn(async () => {}), needsHydration: vi.fn(),
}));
vi.mock('../services/syncEngine', () => ({ clearSyncState: vi.fn() }));
vi.mock('../services/endSession', () => ({
  dropIfForgotten: () => false, endSession: async () => {}, forgetSession: () => {}, isSessionRemoval: () => false,
}));
vi.mock('../services/accountDeletion', () => ({
  fetchAccountDeletionRequest: async () => ({ request: null, error: null }),
  isActiveAccountDeletionRequest: () => false,
}));

const latest = { auth: null as unknown as ReturnType<typeof useAuth> };
function Probe() {
  const value = useAuth();
  useLayoutEffect(() => { latest.auth = value; });
  return null;
}

type Run = { userId: string; signal: AbortSignal; finish: () => void; fail: () => void };
let runs: Run[];

const settle = (ms = 0) => act(async () => { await vi.advanceTimersByTimeAsync(ms); });
const signIn = async (id: string | null) => {
  act(() => auth.change('SIGNED_IN', id && ({ access_token: id, user: { id } } as Session)));
  await settle();
};

beforeEach(async () => {
  vi.useFakeTimers();
  vi.spyOn(console, 'warn').mockImplementation(() => {});
  runs = [];
  vi.mocked(needsHydration).mockResolvedValue(true);
  vi.mocked(hydrateFromServer).mockImplementation((userId, signal) => new Promise((resolve, reject) => {
    runs.push({ userId, signal: signal!, finish: resolve, fail: () => reject(new Error('down')) });
  }));
  render(<AuthProvider><Probe /></AuthProvider>);
});

afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
});

describe('a first download', () => {
  it('that ends in time opens the app, and is not late', async () => {
    await signIn('a');
    expect(latest.auth.isHydrating).toBe(true);
    runs[0].finish();
    await settle();
    expect(latest.auth.isHydrating).toBe(false);
    await settle(20_000);
    expect(latest.auth.lateDownloads).toBe(0);
  });

  it('that takes longer goes on after the app opens, and is reported when it ends', async () => {
    await signIn('a');
    await settle(10_000);
    expect(latest.auth.isHydrating).toBe(false);
    expect(latest.auth.lateDownloads).toBe(0);
    expect(runs[0].signal.aborted).toBe(false);

    runs[0].finish();
    await settle();
    expect(latest.auth.lateDownloads).toBe(1);
    expect(latest.auth.isHydrating).toBe(false);
  });

  it('that fails late is not reported', async () => {
    await signIn('a');
    await settle(10_000);
    runs[0].fail();
    await settle();
    expect(latest.auth.lateDownloads).toBe(0);
  });

  it('is stopped by a sign-out before the offline notes are deleted', async () => {
    await signIn('a');
    await settle(10_000);
    vi.mocked(clearOfflineData).mockImplementationOnce(async () => {
      expect(runs[0].signal.aborted).toBe(true);
    });
    await act(() => latest.auth.signOut());
    expect(clearOfflineData).toHaveBeenCalledTimes(1);
    runs[0].finish();
    await settle();
    expect(latest.auth.lateDownloads).toBe(0);
  });

  it('is stopped when the session goes, and starts again for the same user', async () => {
    await signIn('a');
    await signIn(null);
    expect(runs[0].signal.aborted).toBe(true);

    await signIn('a');
    expect(runs).toHaveLength(2);
    expect(latest.auth.isHydrating).toBe(true);
    // The old one ends now. The app still waits for the new one.
    runs[0].finish();
    await settle();
    expect(latest.auth.isHydrating).toBe(true);
    runs[1].finish();
    await settle();
    expect(latest.auth.isHydrating).toBe(false);
  });

  it('is stopped when another user signs in', async () => {
    await signIn('a');
    await signIn('b');
    expect(runs.map((run) => [run.userId, run.signal.aborted])).toEqual([['a', true], ['b', false]]);
    runs[0].finish();
    await settle();
    expect(latest.auth.isHydrating).toBe(true);
  });

  it('goes on when only the token is refreshed', async () => {
    await signIn('a');
    await signIn('a');
    expect(runs).toHaveLength(1);
    expect(runs[0].signal.aborted).toBe(false);
  });
});
