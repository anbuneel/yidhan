/**
 * Where a client reads its account's encryption fields (item 136): one row in
 * `account_vaults`, plus a copy of it on this device for an offline unlock.
 *
 * Until item 136 the fields sat in `user_metadata` and came with the session, so
 * a missing salt could only mean a new account. A row needs a request, and a
 * request can fail. **A failed read must never look like a new account:** setup
 * would then make a second key, and notes under the first one would not open.
 *
 * Writes are in `vaultWrites.ts`, out of the app shell.
 *
 * Design: `docs/plans/2026-12-21-vault-table-design.md`.
 */

import type { User } from '@supabase/supabase-js';
import { isSupabaseSessionKey } from '../appGate';
import { supabase } from '../lib/supabase';
import { reportReliabilityIssue } from '../utils/reliabilityTelemetry';

/** The six encryption fields, under the names they had in `user_metadata`. */
export type VaultData = Record<string, unknown>;

export interface VaultRow {
  data: VaultData;
  /** Every write names the revision it read; the database refuses any other. */
  revision: number;
}

/**
 * - `loading`: no copy on this device, and the first read is running.
 * - `set-up`: the server's row, or this device's copy of it.
 * - `not-set-up`: the server answered for this user, and no key exists anywhere.
 * - `unavailable`: anything else. Never offer setup here.
 */
export type VaultStatus = 'loading' | 'set-up' | 'not-set-up' | 'unavailable';

export interface VaultState {
  userId: string | null;
  status: VaultStatus;
  data: VaultData | null;
}

type VaultRead =
  | { status: 'row'; row: VaultRow }
  | { status: 'none' }
  /** No row, but `user_metadata` still holds a key: an old client set this account up. */
  | { status: 'stray' }
  /** The session belongs to someone else now. */
  | { status: 'other-account' }
  | { status: 'failed' };

export interface VaultStore {
  /** Point the store at the signed-in user. Safe to call on every render. */
  open(user: User | null): void;
  getState(): VaultState;
  subscribe(listener: () => void): () => void;
  /** Ask the server now. A row it returns also becomes the state. Never rejects. */
  read(userId: string): Promise<VaultRead>;
  /** Read for the open user and settle the state. Joins a refresh already running. */
  refresh(): Promise<VaultRead>;
  /** The newest fields for an unlock: a fresh row if one comes in time, else the copy. */
  dataForUnlock(): Promise<VaultData | null>;
  /** A row the server returned. Ignored for another user, or when a newer one is known. */
  remember(userId: string, row: VaultRow): void;
}

const READ_TIMEOUT_MS = 10_000;
const UNLOCK_WAIT_MS = 3_000;

const COPY_SUFFIX = '-vault-copy';

function copyKey(userId: string): string {
  return `yidhan-${userId}${COPY_SUFFIX}`;
}

function dropCopy(key: string): void {
  try {
    localStorage.removeItem(key);
  } catch {
    // Unreadable storage holds no copy.
  }
}

/** Real fields, not the `moved` marker migration B leaves, which is not base64. */
function isUsable(data: unknown): data is VaultData {
  const salt = (data as VaultData | null | undefined)?.encryption_salt;
  if (typeof salt !== 'string') return false;
  try {
    return atob(salt).length > 0;
  } catch {
    return false;
  }
}

function readCopy(userId: string): VaultData | null {
  try {
    const copy = JSON.parse(localStorage.getItem(copyKey(userId)) ?? 'null') as VaultRow | null;
    return isUsable(copy?.data) ? copy.data : null;
  } catch {
    return null;
  }
}

function writeCopy(userId: string, row: VaultRow): void {
  try {
    localStorage.setItem(copyKey(userId), JSON.stringify(row));
  } catch (err) {
    // Only an offline unlock after a restart needs it.
    console.warn('[vaultStore] Could not keep a copy of the vault row:', err);
  }
}

/**
 * Remove every copy but this user's. With nobody signed in, only once Supabase's own
 * session is gone too: a stored session it could not refresh offline comes back later,
 * and its copy is what opens the notes until then.
 */
export function clearOtherVaultCopies(userId: string | null): void {
  try {
    const keys = Array.from({ length: localStorage.length }, (_, i) => localStorage.key(i) ?? '');
    if (userId === null && keys.some(isSupabaseSessionKey)) return;
    const own = userId && copyKey(userId);
    keys.filter((key) => key.endsWith(COPY_SUFFIX) && key !== own).forEach(dropCopy);
  } catch {
    // Unreadable storage holds no copy.
  }
}

function within<T>(ms: number, work: Promise<T>, late: T): Promise<T> {
  let timer: ReturnType<typeof setTimeout>;
  const timeout = new Promise<T>((resolve) => { timer = setTimeout(() => resolve(late), ms); });
  return Promise.race([work, timeout]).finally(() => clearTimeout(timer));
}

function report(message: string): void {
  reportReliabilityIssue({ category: 'vault', message, level: 'warning', data: { source: 'vault_store' } });
}

const FAILED: VaultRead = { status: 'failed' };

export function createVaultStore(): VaultStore {
  let state: VaultState = { userId: null, status: 'not-set-up', data: null };
  /** The newest row the server confirmed for the open user. */
  let latest: VaultRow | null = null;
  let refreshing: Promise<VaultRead> | null = null;
  const listeners = new Set<() => void>();

  const setState = (next: VaultState) => {
    state = next;
    listeners.forEach((listener) => listener());
  };

  const open = (user: User | null) => {
    const userId = user?.id ?? null;
    if (userId === state.userId) return;
    // Signed out or switched account in this tab: the copy goes with the session.
    if (state.userId) dropCopy(copyKey(state.userId));
    latest = null;
    refreshing = null;
    // The session's own fields stand in for a copy on the first launch after the
    // move, so a writer who updates and then goes offline can still unlock.
    const data = user && (readCopy(user.id) ?? (isUsable(user.user_metadata) ? user.user_metadata : null));
    // No listeners: this runs while the provider renders, which reads the state next.
    state = { userId, data, status: data ? 'set-up' : user ? 'loading' : 'not-set-up' };
  };

  const remember = (userId: string, row: VaultRow) => {
    if (userId !== state.userId || (latest && row.revision < latest.revision)) return;
    const known = latest?.revision === row.revision && state.status === 'set-up';
    latest = row;
    if (known) return;
    writeCopy(userId, row);
    setState({ userId, status: 'set-up', data: row.data });
  };

  const ask = async (userId: string): Promise<VaultRead> => {
    try {
      const { data: row, error } = await supabase
        .from('account_vaults')
        .select('data, revision')
        .eq('user_id', userId)
        .maybeSingle();
      if (error) return FAILED;
      if (row) {
        remember(userId, row);
        return { status: 'row', row };
      }
      // No row also reads this way under another account's session, and for an account
      // an old client set up. Only the auth server can tell those from a new one.
      const { data: { user }, error: userError } = await supabase.auth.getUser();
      if (userError || !user) return FAILED;
      if (user.id !== userId) return { status: 'other-account' };
      // A row was confirmed while this ran, such as this tab's own setup. Rows never go.
      if (latest && state.userId === userId) return { status: 'row', row: latest };
      const old = user.user_metadata;
      return { status: old?.encryption_salt != null || old?.vault != null ? 'stray' : 'none' };
    } catch {
      return FAILED;
    }
  };

  const read = (userId: string): Promise<VaultRead> =>
    navigator.onLine === false ? Promise.resolve(FAILED) : within(READ_TIMEOUT_MS, ask(userId), FAILED);

  const settle = (result: VaultRead) => {
    // A row confirmed while this read ran is the better answer.
    if (latest) return;
    if (result.status === 'none' && !state.data) {
      setState({ ...state, status: 'not-set-up' });
    } else if (result.status === 'none' || result.status === 'stray') {
      // This device or `user_metadata` knows of a key the table does not hold.
      report(result.status === 'none' ? 'Vault row missing for a known account' : 'Vault never moved to its table');
      setState({ ...state, status: 'unavailable' });
    } else if (result.status !== 'row' && state.status === 'loading') {
      setState({ ...state, status: 'unavailable' });
    }
  };

  const refresh = (): Promise<VaultRead> => {
    const { userId } = state;
    if (!userId) return Promise.resolve(FAILED);
    if (refreshing) return refreshing;
    const run: Promise<VaultRead> = read(userId).then((result) => {
      if (refreshing === run) {
        refreshing = null;
        settle(result);
      }
      return result;
    });
    refreshing = run;
    return run;
  };

  const dataForUnlock = async () => {
    await within(UNLOCK_WAIT_MS, refresh(), FAILED);
    return state.status === 'set-up' ? state.data : null;
  };

  return {
    open,
    getState: () => state,
    subscribe: (listener) => {
      listeners.add(listener);
      return () => { listeners.delete(listener); };
    },
    read,
    refresh,
    dataForUnlock,
    remember,
  };
}
