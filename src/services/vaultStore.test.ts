/**
 * Item 136: what a client concludes from the vault row, and above all what it must
 * not conclude. Test ids refer to docs/plans/2026-12-21-vault-table-design.md.
 */

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { User } from '@supabase/supabase-js';

const { server, mockReport } = await vi.hoisted(async () => {
  const { createVaultServer } = await import('../test/accountVaultServer');
  return { server: createVaultServer(), mockReport: vi.fn() };
});
vi.mock('../lib/supabase', () => ({ supabase: server.client }));
vi.mock('../utils/reliabilityTelemetry', () => ({
  addReliabilityBreadcrumb: vi.fn(),
  reportReliabilityIssue: mockReport,
}));

import { clearOtherVaultCopies, createVaultStore } from './vaultStore';
import { insertVaultRow, updateVaultRow } from './vaultWrites';
import { MOVED_METADATA } from '../test/accountVaultServer';

const ID = 'user-1';
const COPY = `yidhan-${ID}-vault-copy`;
const SESSION = 'sb-project-auth-token';
const DATA = { encryption_salt: 'c2FsdA==', vault: { version: 1, wrapVersion: 1 } };
const NEWER = { ...DATA, vault: { version: 1, wrapVersion: 2 } };

const user = (metadata: Record<string, unknown> = MOVED_METADATA, id = ID) =>
  ({ id, user_metadata: metadata }) as unknown as User;
const copyOf = (data: unknown) => localStorage.setItem(COPY, JSON.stringify({ data, revision: 1 }));
const readFails = async () => ({ data: null, error: { message: 'fetch failed', code: '' } });

function openStore(as = user()) {
  const store = createVaultStore();
  store.open(as);
  return store;
}

beforeEach(() => {
  localStorage.clear();
  mockReport.mockReset();
  server.reset(ID, DATA);
});

afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
});

describe('reading the row', () => {
  it('starts loading, then is set up, and keeps a copy', async () => {
    const store = openStore();
    expect(store.getState()).toEqual({ userId: ID, status: 'loading', data: null });
    await store.refresh();
    expect(store.getState()).toEqual({ userId: ID, status: 'set-up', data: DATA });
    expect(JSON.parse(localStorage.getItem(COPY)!)).toEqual({ data: DATA, revision: 1 });
  });

  it('a new account is not set up, once both the table and the auth server say so', async () => {
    server.reset(ID);
    const store = openStore(user({}));
    expect(store.getState().status).toBe('loading');
    await store.refresh();
    expect(store.getState().status).toBe('not-set-up');
    expect(mockReport).not.toHaveBeenCalled();
  });

  it('signed out is neither loading nor unavailable', () => {
    const store = createVaultStore();
    store.open(null);
    expect(store.getState()).toEqual({ userId: null, status: 'not-set-up', data: null });
  });

  it('two refreshes at once make one request', async () => {
    const store = openStore();
    await Promise.all([store.refresh(), store.refresh()]);
    expect(server.read).toHaveBeenCalledTimes(1);
  });

  it('an older answer that arrives late does not replace a newer row', () => {
    const store = openStore();
    store.remember(ID, { data: NEWER, revision: 2 });
    store.remember(ID, { data: DATA, revision: 1 });
    expect(store.getState().data).toEqual(NEWER);
    expect(JSON.parse(localStorage.getItem(COPY)!).revision).toBe(2);
  });
});

describe('N1: setup is never offered when the read did not answer', () => {
  const failures: [string, () => void][] = [
    ['the row cannot be read', () => { server.read.mockImplementation(readFails); }],
    ['the request throws', () => { server.read.mockRejectedValue(new TypeError('Failed to fetch')); }],
    ['there is no row and the user cannot be read', () => {
      server.reset(ID);
      server.getUser.mockResolvedValue({ data: { user: null }, error: { message: 'offline' } });
    }],
    ['the answer is for another user', () => {
      server.reset(ID);
      server.getUser.mockResolvedValue({ data: { user: { id: 'someone-else', user_metadata: {} } }, error: null });
    }],
    ['the browser is offline', () => { vi.spyOn(navigator, 'onLine', 'get').mockReturnValue(false); }],
  ];
  it.each(failures)('%s', async (_name, arrange) => {
    arrange();
    const store = openStore(user({}));
    await store.refresh();
    expect(store.getState()).toEqual({ userId: ID, status: 'unavailable', data: null });
  });

  it('the read never answers', async () => {
    vi.useFakeTimers();
    server.read.mockImplementation(() => new Promise(() => {}));
    const store = openStore();
    const done = store.refresh();
    await vi.advanceTimersByTimeAsync(10_000);
    await done;
    expect(store.getState().status).toBe('unavailable');
  });

  it('a later read that answers recovers', async () => {
    server.read.mockImplementationOnce(readFails);
    const store = openStore();
    await store.refresh();
    expect(store.getState().status).toBe('unavailable');
    await store.refresh();
    expect(store.getState().status).toBe('set-up');
  });

  it('a failed read leaves a new account on its setup screen', async () => {
    server.reset(ID);
    const store = openStore(user({}));
    await store.refresh();
    server.read.mockImplementation(readFails);
    await store.refresh();
    expect(store.getState().status).toBe('not-set-up');
  });
});

describe('N2: no row, but a key is known', () => {
  it.each([
    ['a salt', { encryption_salt: 'c2FsdA==' }],
    ['the marker migration B leaves', MOVED_METADATA],
    ['a vault with no salt', { vault: { version: 1 } }],
  ])('user_metadata still holds %s: unavailable and reported', async (_name, metadata) => {
    server.reset(ID);
    server.account.user_metadata = metadata;
    // The session predates it, so only the fresh user shows it.
    const store = openStore(user({}));
    await store.refresh();
    expect(store.getState().status).toBe('unavailable');
    expect(mockReport).toHaveBeenCalledTimes(1);
  });

  it('this device holds a copy: unavailable and reported, never setup', async () => {
    server.reset(ID);
    copyOf(DATA);
    const store = openStore(user({}));
    await store.refresh();
    expect(store.getState()).toEqual({ userId: ID, status: 'unavailable', data: DATA });
    expect(await store.dataForUnlock()).toBeNull();
    expect(mockReport).toHaveBeenCalled();
  });
});

describe("N6 to N8: this device's copy", () => {
  it('N6: opens with the copy at once, and keeps it when the read fails', async () => {
    copyOf(DATA);
    server.read.mockImplementation(readFails);
    const store = openStore();
    expect(store.getState()).toEqual({ userId: ID, status: 'set-up', data: DATA });
    expect(await store.dataForUnlock()).toEqual(DATA);
    expect(store.getState().status).toBe('set-up');
  });

  it('N6: with no copy, real fields in the session stand in for it', async () => {
    server.read.mockImplementation(readFails);
    const store = openStore(user(DATA));
    expect(await store.dataForUnlock()).toEqual(DATA);
  });

  it('N8: the marker in the session does not', async () => {
    server.read.mockImplementation(readFails);
    const store = openStore(user(MOVED_METADATA));
    expect(store.getState().status).toBe('loading');
    expect(await store.dataForUnlock()).toBeNull();
    expect(store.getState().status).toBe('unavailable');
  });

  it('an unlock uses the fresh row over the copy', async () => {
    copyOf(DATA);
    server.data = NEWER;
    expect(await openStore().dataForUnlock()).toEqual(NEWER);
  });

  it('an unlock waits 3 seconds for a slow row, then uses the copy', async () => {
    vi.useFakeTimers();
    copyOf(DATA);
    server.read.mockImplementation(() => new Promise(() => {}));
    let data: unknown = 'waiting';
    void openStore().dataForUnlock().then((found) => { data = found; });
    await vi.advanceTimersByTimeAsync(2_900);
    expect(data).toBe('waiting');
    await vi.advanceTimersByTimeAsync(200);
    expect(data).toEqual(DATA);
  });

  it.each(['not json', '{"data":{}}', '{"data":{"encryption_salt":"moved"}}', 'null'])(
    'a copy it cannot use is ignored: %s',
    (raw) => {
      localStorage.setItem(COPY, raw);
      expect(openStore().getState().status).toBe('loading');
    }
  );

  it('N7: signing out or switching account removes it, and a late answer does not bring it back', async () => {
    copyOf(DATA);
    let answer!: () => void;
    server.read.mockImplementationOnce((userId) => new Promise((resolve) => { answer = () => resolve(server.select(userId)); }));
    const store = openStore();
    const late = store.refresh();
    store.open(null);
    expect(localStorage.getItem(COPY)).toBeNull();
    answer();
    await late;
    expect(localStorage.getItem(COPY)).toBeNull();
    expect(store.getState()).toEqual({ userId: null, status: 'not-set-up', data: null });
  });

  it("the previous account's late answer changes nothing for the next one", async () => {
    let answer!: () => void;
    server.read.mockImplementationOnce(() => new Promise((resolve) => {
      answer = () => resolve({ data: { data: DATA, revision: 1 }, error: null });
    }));
    const store = openStore();
    const late = store.refresh();
    store.open(user({}, 'user-2'));
    answer();
    await late;
    expect(store.getState()).toEqual({ userId: 'user-2', status: 'loading', data: null });
  });

  it('a session that ended while the app was closed leaves no copy, but an unrefreshed one keeps it', () => {
    copyOf(DATA);
    localStorage.setItem(SESSION, '{}');
    clearOtherVaultCopies(null);
    expect(localStorage.getItem(COPY)).not.toBeNull();
    localStorage.removeItem(SESSION);
    clearOtherVaultCopies(null);
    expect(localStorage.getItem(COPY)).toBeNull();
  });

  it("clears only other users' copies, and nothing else", () => {
    copyOf(DATA);
    localStorage.setItem('yidhan-user-2-vault-copy', '{}');
    localStorage.setItem('yidhan-user-2-vault-remember-browser', 'true');
    clearOtherVaultCopies(ID);
    expect(localStorage.getItem(COPY)).not.toBeNull();
    expect(localStorage.getItem('yidhan-user-2-vault-copy')).toBeNull();
    expect(localStorage.getItem('yidhan-user-2-vault-remember-browser')).toBe('true');
  });
});

describe('writing the row', () => {
  it('sends the next revision, filtered on the one it read, and the store sees the result', async () => {
    const store = openStore();
    await store.refresh();
    const row = await updateVaultRow(store, ID, { data: DATA, revision: 1 }, NEWER);
    expect(row).toEqual({ data: NEWER, revision: 2 });
    expect(server.write.mock.calls[0][0]).toMatchObject({ kind: 'update', revision: 2, expected: 1, userId: ID });
    expect(store.getState().data).toEqual(NEWER);
  });

  it('a stale revision changes nothing and answers null', async () => {
    const store = openStore();
    server.data = NEWER;
    expect(await updateVaultRow(store, ID, { data: DATA, revision: 1 }, DATA)).toBeNull();
    expect(server.data).toEqual(NEWER);
  });

  it('a refused write throws', async () => {
    server.data = NEWER;
    await expect(updateVaultRow(openStore(), ID, { data: NEWER, revision: 2 }, DATA)).rejects.toThrow(/cannot go down/);
  });

  it('setup answers null when a key exists, in the table or in user_metadata, and throws otherwise', async () => {
    const store = openStore();
    expect(await insertVaultRow(store, ID, DATA)).toBeNull();
    server.reset(ID);
    server.account.user_metadata = MOVED_METADATA;
    expect(await insertVaultRow(store, ID, DATA)).toBeNull();
    server.reset(ID);
    server.write.mockResolvedValueOnce({ data: null, error: { message: 'timeout', code: '57014' } });
    await expect(insertVaultRow(store, ID, DATA)).rejects.toThrow('timeout');
    expect(await insertVaultRow(store, ID, DATA)).toEqual({ data: DATA, revision: 1 });
  });

  it("this tab's own setup is not undone by a read that started before it", async () => {
    server.reset(ID);
    const store = openStore(user({}));
    server.getUser.mockImplementationOnce(async () => {
      await insertVaultRow(store, ID, DATA);
      return { data: { user: { id: ID, user_metadata: {} } }, error: null };
    });
    await store.refresh();
    expect(store.getState()).toEqual({ userId: ID, status: 'set-up', data: DATA });
    expect(mockReport).not.toHaveBeenCalled();
  });
});
