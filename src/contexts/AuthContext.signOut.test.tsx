/**
 * Sign-out against the real Supabase auth client, with only the network faked. A mocked
 * client hides the bug these cover: the real one keeps the session when it cannot reach
 * the server.
 */
import { useLayoutEffect } from 'react';
import { act, render, screen, waitFor } from '@testing-library/react';
import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { useAuth } from './authState';
import { AuthProvider } from './AuthContext';
import { clearOfflineData, closeOfflineData, hasUnsentOfflineWork } from '../services/offlineNotes';
import { heldSaves } from '../stores/heldSaves';
import { endSession, SERVER_SIGN_OUT_MS } from '../services/endSession';

const holder = vi.hoisted(() => ({ client: null as unknown }));
vi.mock('../lib/supabase', () => ({ get supabase() { return holder.client; } }));
vi.mock('../services/offlineNotes', () => ({
  hydrateFromServer: vi.fn(async () => {}),
  clearOfflineData: vi.fn(async () => {}),
  closeOfflineData: vi.fn(),
  hasUnsentOfflineWork: vi.fn(async () => false),
  needsHydration: vi.fn(async () => false),
}));
vi.mock('../services/syncEngine', () => ({ clearSyncState: vi.fn() }));
vi.mock('../services/accountDeletion', () => ({
  fetchAccountDeletionRequest: vi.fn(async () => ({ request: null, error: null })),
  isActiveAccountDeletionRequest: () => false,
}));

const SESSION_KEY = 'sb-abcdefghijklmnop-auth-token';
const VERIFIER_KEY = `${SESSION_KEY}-code-verifier`;

const base64url = (value: unknown) =>
  btoa(JSON.stringify(value)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');

function makeSession(sessionId: string, { expiresIn = 3600, userId = 'user-1' } = {}) {
  const expiresAt = Math.floor(Date.now() / 1000) + expiresIn;
  return {
    access_token: `${base64url({ alg: 'HS256' })}.${base64url({ session_id: sessionId, sub: userId, exp: expiresAt })}.c2ln`,
    refresh_token: `refresh-${sessionId}`,
    token_type: 'bearer',
    expires_in: expiresIn,
    expires_at: expiresAt,
    user: { id: userId, email: 'reader@example.test', app_metadata: {}, user_metadata: {}, aud: 'authenticated', created_at: '' },
  };
}

type Responder = (url: string, init?: RequestInit) => Promise<Response>;
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
const noNetwork: Responder = async () => { throw new TypeError('Failed to fetch'); };

let respond: Responder;
const requests: string[] = [];
let online = true;
/** One per test: a forgotten session stays forgotten for the life of the module. */
let sessionId = '';
let count = 0;
const latest = { auth: null as unknown as ReturnType<typeof useAuth> };

function Probe() {
  const auth = useAuth();
  useLayoutEffect(() => { latest.auth = auth; });
  return <p>{auth.loading ? 'loading' : auth.user ? `signed in ${auth.user.id}` : 'signed out'}</p>;
}

const client = () => holder.client as SupabaseClient;
const logouts = () => requests.filter((url) => url.includes('/logout'));

/** `memory` stands for the auth client's own fallback where localStorage is blocked. */
async function start({ memory }: { memory?: Map<string, string> } = {}) {
  const stored = JSON.stringify(makeSession(sessionId));
  if (memory) memory.set(SESSION_KEY, stored);
  else localStorage.setItem(SESSION_KEY, stored);
  holder.client = createClient('https://abcdefghijklmnop.supabase.co', 'anon', {
    auth: {
      autoRefreshToken: false,
      ...(memory && { storage: {
        getItem: (key: string) => memory.get(key) ?? null,
        setItem: (key: string, value: string) => { memory.set(key, value); },
        removeItem: (key: string) => { memory.delete(key); },
      } }),
    },
    global: {
      fetch: (input, init) => {
        requests.push(String(input));
        return respond(String(input), init);
      },
    },
  });
  render(<AuthProvider><Probe /></AuthProvider>);
  await screen.findByText('signed in user-1');
}

/** What another tab's change looks like here: storage has changed, then the event. */
function otherTabWrites(key: string, newValue: string | null) {
  if (newValue === null) localStorage.removeItem(key);
  else localStorage.setItem(key, newValue);
  act(() => { window.dispatchEvent(new StorageEvent('storage', { key, newValue })); });
}

beforeEach(() => {
  localStorage.clear();
  requests.length = 0;
  online = true;
  sessionId = `session-${++count}`;
  respond = async () => new Response(null, { status: 204 });
  vi.spyOn(navigator, 'onLine', 'get').mockImplementation(() => online);
  vi.mocked(clearOfflineData).mockReset().mockResolvedValue(undefined);
  vi.mocked(closeOfflineData).mockReset();
  vi.mocked(hasUnsentOfflineWork).mockReset().mockResolvedValue(false);
});

afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
});

describe('sign-out without the server', () => {
  it('offline: signs out, removes the stored session and sends nothing', async () => {
    await start();
    localStorage.setItem(VERIFIER_KEY, '"v"');
    online = false;
    respond = noNetwork;

    await act(() => latest.auth.signOut());

    expect(screen.getByText('signed out')).toBeInTheDocument();
    expect(localStorage.getItem(SESSION_KEY)).toBeNull();
    expect(localStorage.getItem(VERIFIER_KEY)).toBeNull();
    expect(clearOfflineData).toHaveBeenCalledOnce();
    expect(requests).toEqual([]);
    expect((await client().auth.getSession()).data.session).toBeNull();
  });

  it('the browser says online but nothing is reachable: still signs out', async () => {
    await start();
    respond = noNetwork;
    await act(() => latest.auth.signOut());
    expect(logouts()).toHaveLength(1);
    expect(screen.getByText('signed out')).toBeInTheDocument();
    expect(localStorage.getItem(SESSION_KEY)).toBeNull();
  });

  it('the server answers 500: still signs out', async () => {
    await start();
    respond = async () => json({ message: 'down' }, 500);
    await act(() => latest.auth.signOut());
    expect(screen.getByText('signed out')).toBeInTheDocument();
    expect(localStorage.getItem(SESSION_KEY)).toBeNull();
  });

  it('the server never answers: signs out after the wait, not before', async () => {
    await start();
    respond = () => new Promise(() => {});
    vi.useFakeTimers();
    let done = false;
    const signingOut = latest.auth.signOut().then(() => { done = true; });
    await act(() => vi.advanceTimersByTimeAsync(SERVER_SIGN_OUT_MS - 1));
    expect(done).toBe(false);
    expect(localStorage.getItem(SESSION_KEY)).not.toBeNull();
    await act(() => vi.advanceTimersByTimeAsync(1));
    await act(() => signingOut);
    expect(screen.getByText('signed out')).toBeInTheDocument();
    expect(localStorage.getItem(SESSION_KEY)).toBeNull();
  });

  it('offline with an expired token: signs out at once, with no refresh', async () => {
    await start();
    localStorage.setItem(SESSION_KEY, JSON.stringify(makeSession(sessionId, { expiresIn: -60 })));
    online = false;
    respond = noNetwork;
    await act(() => latest.auth.signOut());
    expect(requests).toEqual([]);
    expect(screen.getByText('signed out')).toBeInTheDocument();
    expect(localStorage.getItem(SESSION_KEY)).toBeNull();
  });

  it('keeps settings that are not the session', async () => {
    await start();
    localStorage.setItem('yidhan-theme', 'dark');
    online = false;
    await act(() => latest.auth.signOut());
    expect(localStorage.getItem('yidhan-theme')).toBe('dark');
  });

  it('signs out even when the offline notes cannot be deleted', async () => {
    await start();
    online = false;
    vi.mocked(clearOfflineData).mockRejectedValue(new Error('blocked'));
    await act(() => latest.auth.signOut());
    expect(screen.getByText('signed out')).toBeInTheDocument();
    expect(localStorage.getItem(SESSION_KEY)).toBeNull();
  });
});

describe('where localStorage is blocked', () => {
  it.each([true, false])('reloads, to clear the session held in memory (online: %s)', async (isOnline) => {
    await start({ memory: new Map() });
    online = isOnline;
    const reload = vi.fn();
    await endSession(latest.auth.session, reload);
    expect(logouts()).toHaveLength(isOnline ? 1 : 0);
    expect(reload).toHaveBeenCalledOnce();
  });

  it.each([true, false])('does not reload when the session was stored (online: %s)', async (isOnline) => {
    await start();
    online = isOnline;
    const reload = vi.fn();
    await endSession(latest.auth.session, reload);
    expect(localStorage.getItem(SESSION_KEY)).toBeNull();
    expect(reload).not.toHaveBeenCalled();
  });
});

describe('sign-out with the server', () => {
  it('ends every session of the account, as before', async () => {
    await start();
    await act(() => latest.auth.signOut());
    expect(logouts()).toHaveLength(1);
    expect(logouts()[0]).toContain('scope=global');
    expect(screen.getByText('signed out')).toBeInTheDocument();
    expect(localStorage.getItem(SESSION_KEY)).toBeNull();
  });
});

describe('sign-out with the server and an expired token', () => {
  it('refreshes first, so the other devices are signed out too', async () => {
    await start();
    // Expire what the app holds, as a laptop waking from sleep would.
    const later = Date.now() + 2 * 3600 * 1000;
    vi.spyOn(Date, 'now').mockReturnValue(later);
    const refreshed = makeSession(sessionId);
    const tokens: (string | null)[] = [];
    respond = async (url, init) => {
      if (url.includes('/token')) return json(refreshed);
      tokens.push(new Headers(init?.headers).get('Authorization'));
      return new Response(null, { status: 204 });
    };
    await act(() => latest.auth.signOut());
    expect(logouts()).toHaveLength(1);
    expect(logouts()[0]).toContain('scope=global');
    expect(tokens).toEqual([`Bearer ${refreshed.access_token}`]);
    expect(screen.getByText('signed out')).toBeInTheDocument();
    expect(localStorage.getItem(SESSION_KEY)).toBeNull();
  });
});

describe('a refresh still running when the reader signs out offline', () => {
  async function signOutDuringRefresh() {
    await start();
    let finish!: (response: Response) => void;
    respond = (url) => url.includes('/token')
      ? new Promise((resolve) => { finish = resolve; })
      : Promise.resolve(new Response(null, { status: 204 }));
    const refreshing = client().auth.refreshSession();
    await waitFor(() => expect(requests.some((url) => url.includes('/token'))).toBe(true));
    online = false;
    await act(() => latest.auth.signOut());
    expect(screen.getByText('signed out')).toBeInTheDocument();
    online = true;
    await act(async () => {
      finish(json(makeSession(sessionId)));
      await refreshing;
    });
  }

  it('does not sign the reader back in, and ends that session only', async () => {
    await signOutDuringRefresh();
    expect(screen.getByText('signed out')).toBeInTheDocument();
    expect(localStorage.getItem(SESSION_KEY)).toBeNull();
    await waitFor(() => expect(logouts()).toHaveLength(1));
    expect(logouts()[0]).toContain('scope=local');
  });

  it('a new sign-in to the same account afterwards is kept', async () => {
    await signOutDuringRefresh();
    await waitFor(() => expect(logouts()).toHaveLength(1));
    respond = async () => json(makeSession('a-new-sign-in'));
    await act(async () => { await latest.auth.signIn('reader@example.test', 'not-a-real-password'); });
    expect(screen.getByText('signed in user-1')).toBeInTheDocument();
    expect(localStorage.getItem(SESSION_KEY)).not.toBeNull();
    expect(logouts()).toHaveLength(1);
  });
});

describe('a sign-in made after the wait ran out', () => {
  async function signInAgain() {
    respond = async () => json(makeSession('second-sign-in'));
    await act(async () => { await latest.auth.signIn('reader@example.test', 'not-a-real-password'); });
    expect(screen.getByText('signed in user-1')).toBeInTheDocument();
  }
  const expectStillSignedIn = () => {
    expect(screen.getByText('signed in user-1')).toBeInTheDocument();
    expect(localStorage.getItem(SESSION_KEY)).toContain('refresh-second-sign-in');
  };
  async function signOutTimesOut() {
    vi.useFakeTimers();
    const signingOut = latest.auth.signOut();
    await act(() => vi.advanceTimersByTimeAsync(SERVER_SIGN_OUT_MS));
    await act(() => signingOut);
    vi.useRealTimers();
    expect(screen.getByText('signed out')).toBeInTheDocument();
  }

  it('is kept when the old request is answered late', async () => {
    await start();
    let finish!: (response: Response) => void;
    respond = () => new Promise((resolve) => { finish = resolve; });
    await signOutTimesOut();
    await signInAgain();
    await act(async () => { finish(new Response(null, { status: 204 })); });
    await act(() => new Promise((resolve) => setTimeout(resolve, 20)));
    expectStillSignedIn();
  });

  it('is kept, and a late profile save shows nobody, when the auth client was busy', async () => {
    await start();
    let finish!: (response: Response) => void;
    respond = (url) => url.includes('/user')
      ? new Promise((resolve) => { finish = resolve; })
      : new Promise(() => {});
    const saving = latest.auth.updateProfile('New Name');
    await waitFor(() => expect(requests.some((url) => url.includes('/user'))).toBe(true));
    await signOutTimesOut();
    await act(async () => {
      finish(json({ ...makeSession(sessionId).user, user_metadata: { full_name: 'New Name' } }));
      await saving;
    });
    expect(screen.getByText('signed out')).toBeInTheDocument();
    expect(latest.auth.session).toBeNull();
    await signInAgain();
    await act(() => new Promise((resolve) => setTimeout(resolve, 20)));
    expectStillSignedIn();
  });

  it('is kept when a refresh of the old session finishes after it', async () => {
    await start();
    let finish!: (response: Response) => void;
    respond = () => new Promise((resolve) => { finish = resolve; });
    const refreshing = client().auth.refreshSession();
    await waitFor(() => expect(requests.some((url) => url.includes('/token'))).toBe(true));
    const finishRefresh = finish;
    online = false;
    await act(() => latest.auth.signOut());
    online = true;
    await signInAgain();
    await act(async () => {
      finishRefresh(json(makeSession(sessionId)));
      await refreshing;
    });
    expectStillSignedIn();
  });
});

describe('another tab', () => {
  it('a refresh running here does not undo a sign-out made there', async () => {
    await start();
    let finish!: (response: Response) => void;
    respond = () => new Promise((resolve) => { finish = resolve; });
    const refreshing = client().auth.refreshSession();
    await waitFor(() => expect(requests.some((url) => url.includes('/token'))).toBe(true));
    otherTabWrites(SESSION_KEY, null);
    const finishRefresh = finish;
    await act(async () => {
      finishRefresh(json(makeSession(sessionId)));
      await refreshing;
    });
    expect(screen.getByText('signed out')).toBeInTheDocument();
    expect(localStorage.getItem(SESSION_KEY)).toBeNull();
  });

  it('signs out here when the other tab removed the session', async () => {
    await start();
    otherTabWrites(SESSION_KEY, null);
    expect(screen.getByText('signed out')).toBeInTheDocument();
  });

  it.each([
    ['the session was refreshed', SESSION_KEY, JSON.stringify(makeSession('refreshed'))],
    ['a code verifier was removed', VERIFIER_KEY, null],
    ['some other setting was removed', 'yidhan-theme', null],
  ])('stays signed in when %s', async (_what, key, value) => {
    await start();
    otherTabWrites(key, value);
    expect(screen.getByText('signed in user-1')).toBeInTheDocument();
  });

  it('stays signed in when a new session was stored before the event arrived', async () => {
    await start();
    act(() => { window.dispatchEvent(new StorageEvent('storage', { key: SESSION_KEY, newValue: null })); });
    expect(screen.getByText('signed in user-1')).toBeInTheDocument();
  });
});

describe('preserving offline data and warning on unsent work (P2)', () => {
  it('closes without deleting IndexedDB when preserveOfflineData is set', async () => {
    await start();
    await act(() => latest.auth.signOut({ preserveOfflineData: true }));

    expect(screen.getByText('signed out')).toBeInTheDocument();
    expect(closeOfflineData).toHaveBeenCalledOnce();
    expect(clearOfflineData).not.toHaveBeenCalled();
    expect(localStorage.getItem(SESSION_KEY)).toBeNull();
  });

  it('warns before voluntary sign-out discards unsent work, and lets the reader cancel or proceed', async () => {
    await start();
    vi.mocked(hasUnsentOfflineWork).mockResolvedValue(true);
    const before = vi.fn();

    await act(() => latest.auth.requestSignOut!(before));

    expect(await screen.findByText('Unsent changes on this device')).toBeInTheDocument();
    expect(before).not.toHaveBeenCalled();
    expect(clearOfflineData).not.toHaveBeenCalled();
    expect(screen.getByText('signed in user-1')).toBeInTheDocument();

    // Cancel keeps the session and runs nothing.
    await act(async () => {
      screen.getByRole('button', { name: 'Cancel' }).click();
    });
    expect(screen.queryByText('Unsent changes on this device')).not.toBeInTheDocument();
    expect(before).not.toHaveBeenCalled();
    expect(screen.getByText('signed in user-1')).toBeInTheDocument();

    // Confirming runs before-hook and signs out.
    await act(() => latest.auth.requestSignOut!(before));
    await screen.findByText('Unsent changes on this device');
    await act(async () => {
      screen.getByRole('button', { name: 'Sign out anyway' }).click();
    });
    await waitFor(() => expect(screen.getByText('signed out')).toBeInTheDocument());
    expect(before).toHaveBeenCalledOnce();
    expect(clearOfflineData).toHaveBeenCalledOnce();
  });

  it('signs out immediately via requestSignOut when there is no unsent work', async () => {
    await start();
    const before = vi.fn();

    await act(() => latest.auth.requestSignOut!(before));

    expect(screen.queryByText('Unsent changes on this device')).not.toBeInTheDocument();
    expect(before).toHaveBeenCalledOnce();
    expect(clearOfflineData).toHaveBeenCalledOnce();
    expect(screen.getByText('signed out')).toBeInTheDocument();
  });

  it('warns via requestSignOut when failed in-memory saves exist even if IndexedDB is empty', async () => {
    await start();
    heldSaves.open();
    heldSaves.hold(
      {
        key: 'editor-1',
        noteId: 'note-1',
        title: 'Unsaved',
        content: '<p>words</p>',
        baseTitle: '',
        baseContent: '',
        attemptedAt: Date.now(),
        detail: 'disk full',
      },
      heldSaves.session()
    );
    const before = vi.fn();

    try {
      await act(() => latest.auth.requestSignOut!(before));

      expect(await screen.findByText('Unsent changes on this device')).toBeInTheDocument();
      expect(before).not.toHaveBeenCalled();
      expect(clearOfflineData).not.toHaveBeenCalled();
    } finally {
      heldSaves.close();
    }
  });

  it('flushes open editors before checking and warns if flushing fails', async () => {
    await start();
    const flush = vi.fn().mockResolvedValue(false);
    const unregister = heldSaves.registerFlusher(flush);
    const before = vi.fn();

    try {
      await act(() => latest.auth.requestSignOut!(before));

      expect(flush).toHaveBeenCalledOnce();
      expect(await screen.findByText('Unsent changes on this device')).toBeInTheDocument();
      expect(before).not.toHaveBeenCalled();
      expect(clearOfflineData).not.toHaveBeenCalled();
    } finally {
      unregister();
    }
  });

  it('bounds a stalled editor flush before sign-out so the warning modal still opens', async () => {
    await start();
    vi.useFakeTimers();
    const unregister = heldSaves.registerFlusher(() => new Promise<boolean>(() => {}));
    const before = vi.fn();

    try {
      const pending = latest.auth.requestSignOut!(before);
      await act(async () => {
        await vi.advanceTimersByTimeAsync(3000);
        await pending;
      });
      vi.useRealTimers();

      expect(await screen.findByText('Unsent changes on this device')).toBeInTheDocument();
      expect(before).not.toHaveBeenCalled();
      expect(clearOfflineData).not.toHaveBeenCalled();
    } finally {
      vi.useRealTimers();
      unregister();
    }
  });
});
