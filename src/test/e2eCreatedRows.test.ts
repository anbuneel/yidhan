import { appendFileSync, existsSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import {
  readCreatedRows,
  recordCreatedRows,
  removeCreatedRows,
  rowsCreatedBy,
  startCreatedRowsFile,
} from '../../e2e/createdRows.mjs';

const API = 'https://project.supabase.co/rest/v1';
const USER = 'user-1';
const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;
const now = () => new Date().toISOString();

type Row = { id: string; user_id: string; created_at: string };
type Env = Record<string, string>;

/** The account two runs share. Honours the filters the cleanup sends, and nothing else. */
function sharedAccount() {
  const tables: Record<string, Row[]> = { notes: [], tags: [] };
  const state = { deletes: 0, failDeletes: false, signInFails: false, signOut: vi.fn() };
  const connect = vi.fn(() => ({
    auth: {
      signInWithPassword: async () =>
        state.signInFails
          ? { data: { user: null }, error: { message: 'refused' } }
          : { data: { user: { id: USER } }, error: null },
      signOut: state.signOut,
    },
    from: (table: string) => ({
      delete: () => {
        const filters: ((row: Row) => boolean)[] = [];
        const query = {
          eq: (key: keyof Row, value: string) => (filters.push((row) => row[key] === value), query),
          in: (key: keyof Row, values: string[]) => (filters.push((row) => values.includes(row[key])), query),
          gte: (key: keyof Row, value: string) => (filters.push((row) => row[key] >= value), query),
          select: async () => {
            state.deletes += 1;
            if (state.failDeletes) return { data: null, error: { message: 'offline' } };
            const gone = tables[table].filter((row) => filters.every((matches) => matches(row)));
            tables[table] = tables[table].filter((row) => !gone.includes(row));
            return { data: gone, error: null };
          },
        };
        return query;
      },
    }),
  }));
  const add = (table: string, rowId: string, created_at = now()) =>
    tables[table].push({ id: rowId, user_id: USER, created_at });
  const ids = (table: string) => tables[table].map((row) => row.id);
  return { connect, state, add, ids };
}

/** A browser context that replays requests to whoever listens. */
function browserContext() {
  const listeners: ((request: unknown) => void)[] = [];
  return {
    on: (_event: string, listener: (request: unknown) => void) => listeners.push(listener),
    listeners,
    send: (method: string, url: string, body: string | null) =>
      listeners.forEach((listener) => listener({ method: () => method, url: () => url, postData: () => body })),
  };
}

let dir: string;
let account: ReturnType<typeof sharedAccount>;

const startRun = (name: string): Env => {
  const env: Env = {
    VITE_SUPABASE_URL: 'https://project.supabase.co',
    VITE_SUPABASE_ANON_KEY: 'anon',
    E2E_TEST_EMAIL: 'shard@example.com',
    E2E_TEST_PASSWORD: 'not-a-real-password',
    E2E_CREATED_ROWS_FILE: join(dir, `${name}.jsonl`),
  };
  startCreatedRowsFile(env);
  return env;
};
const create = (context: ReturnType<typeof browserContext>, table: string, rowId: string) => {
  context.send('POST', `${API}/${table}?select=*`, JSON.stringify({ id: rowId }));
  account.add(table, rowId);
};
const cleanUp = (env: Env) => removeCreatedRows(env, account.connect as never);

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'created-rows-test-'));
  account = sharedAccount();
  vi.spyOn(console, 'log').mockImplementation(() => {});
  vi.spyOn(console, 'warn').mockImplementation(() => {});
});

afterEach(() => {
  rmSync(dir, { recursive: true, force: true });
  vi.restoreAllMocks();
});

describe('the browser suite cleanup', () => {
  it('leaves the rows of a run that is still going on the same account', async () => {
    const first = startRun('first');
    const second = startRun('second');
    const firstPage = browserContext();
    const secondPage = browserContext();
    recordCreatedRows(firstPage as never, first);
    recordCreatedRows(secondPage as never, second);

    create(firstPage, 'notes', id(1));
    create(firstPage, 'tags', id(2));
    create(secondPage, 'notes', id(3));
    create(secondPage, 'tags', id(4));

    await cleanUp(first);
    expect(account.ids('notes')).toEqual([id(3)]);
    expect(account.ids('tags')).toEqual([id(4)]);

    await cleanUp(second);
    expect(account.ids('notes')).toEqual([]);
    expect(account.ids('tags')).toEqual([]);
  });

  it('never deletes a row from before the run, even one the run sent again', async () => {
    const env = startRun('run');
    const page = browserContext();
    recordCreatedRows(page as never, env);
    page.send('POST', `${API}/notes`, JSON.stringify({ id: id(1) }));
    account.add('notes', id(1), '2026-01-01T00:00:00.000Z');

    await cleanUp(env);
    expect(account.ids('notes')).toEqual([id(1)]);
  });

  it('deletes a long list in parts', async () => {
    const env = startRun('run');
    const page = browserContext();
    recordCreatedRows(page as never, env);
    for (let n = 1; n <= 250; n += 1) create(page, 'notes', id(n));

    await cleanUp(env);
    expect(account.ids('notes')).toEqual([]);
    expect(account.state.deletes).toBe(3);
  });

  it('does nothing the second time, so the step after the suite is free', async () => {
    const env = startRun('run');
    await cleanUp(env);
    expect(existsSync(env.E2E_CREATED_ROWS_FILE)).toBe(false);
    await cleanUp(env);
    expect(account.connect).toHaveBeenCalledTimes(1);
  });

  it('keeps the list when the cleanup fails, and never throws', async () => {
    const env = startRun('run');
    const page = browserContext();
    recordCreatedRows(page as never, env);
    create(page, 'notes', id(1));

    account.state.signInFails = true;
    await cleanUp(env);
    account.state.signInFails = false;
    account.state.failDeletes = true;
    await cleanUp(env);
    account.connect.mockImplementationOnce(() => { throw new Error('no network'); });
    await cleanUp(env);
    expect(account.ids('notes')).toEqual([id(1)]);

    account.state.failDeletes = false;
    await cleanUp(env);
    expect(account.ids('notes')).toEqual([]);
  });

  it('signs out its own session only', async () => {
    await cleanUp(startRun('run'));
    expect(account.state.signOut).toHaveBeenCalledWith({ scope: 'local' });
  });

  it.each([
    ['no URL', { VITE_SUPABASE_URL: '' }],
    ['the placeholder URL', { VITE_SUPABASE_URL: 'https://placeholder.invalid' }],
    ['no email', { E2E_TEST_EMAIL: '' }],
    ['no password', { E2E_TEST_PASSWORD: '' }],
    ['no list', { E2E_CREATED_ROWS_FILE: '' }],
    ['a list that is gone', { E2E_CREATED_ROWS_FILE: '/nowhere/created-rows.jsonl' }],
  ])('does not connect with %s', async (_name, missing) => {
    await cleanUp({ ...startRun('run'), ...missing });
    expect(account.connect).not.toHaveBeenCalled();
  });

  it('does not connect when the list has no start time', async () => {
    const env = startRun('run');
    writeFileSync(env.E2E_CREATED_ROWS_FILE, `${JSON.stringify({ table: 'notes', id: id(1) })}\n`);
    await cleanUp(env);
    expect(account.connect).not.toHaveBeenCalled();
  });
});

describe('the list of created rows', () => {
  it('records creates of notes and tags, one row or several', () => {
    expect(rowsCreatedBy('POST', `${API}/notes?select=updated_at`, JSON.stringify({ id: id(1) })))
      .toEqual([{ table: 'notes', id: id(1) }]);
    expect(rowsCreatedBy('POST', `${API}/tags`, JSON.stringify([{ id: id(2) }, { id: id(3) }])))
      .toEqual([{ table: 'tags', id: id(2) }, { table: 'tags', id: id(3) }]);
  });

  it.each([
    ['an edit', 'PATCH', `${API}/notes?id=eq.${id(1)}`, JSON.stringify({ id: id(1) })],
    ['a read', 'GET', `${API}/notes`, null],
    ['a preflight', 'OPTIONS', `${API}/notes`, null],
    ['a note’s tag', 'POST', `${API}/note_tags`, JSON.stringify({ note_id: id(1), tag_id: id(2) })],
    ['another table', 'POST', `${API}/account_vaults`, JSON.stringify({ id: id(1) })],
    ['a row with no id', 'POST', `${API}/notes`, '{}'],
    ['an id that is not a UUID', 'POST', `${API}/notes`, '{"id":"probe"}'],
    ['a null row', 'POST', `${API}/notes`, 'null'],
    ['a body that is not JSON', 'POST', `${API}/notes`, 'words'],
  ])('ignores %s', (_name, method, url, body) => {
    expect(rowsCreatedBy(method, url, body)).toEqual([]);
  });

  it('listens once to a context that signs in twice', () => {
    const page = browserContext();
    const env = startRun('run');
    recordCreatedRows(page as never, env);
    recordCreatedRows(page as never, env);
    expect(page.listeners).toHaveLength(1);
  });

  it('reads past a last line cut short by a kill', () => {
    const env = startRun('run');
    appendFileSync(env.E2E_CREATED_ROWS_FILE, `${JSON.stringify({ table: 'notes', id: id(1) })}\n{"table":"no`);
    const { startedAt, notes, tags } = readCreatedRows(env.E2E_CREATED_ROWS_FILE);
    expect(startedAt).toBeTruthy();
    expect([...notes]).toEqual([id(1)]);
    expect([...tags]).toEqual([]);
  });

  it('names a file of its own when none is given', () => {
    const env: Env = {};
    startCreatedRowsFile(env);
    expect(existsSync(env.E2E_CREATED_ROWS_FILE)).toBe(true);
    rmSync(join(env.E2E_CREATED_ROWS_FILE, '..'), { recursive: true });
  });
});
