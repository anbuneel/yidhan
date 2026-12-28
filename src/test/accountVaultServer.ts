/**
 * An in-memory `account_vaults` for the vault tests (item 136), with the rules
 * `add_account_vaults.sql` puts in the database: a user sees one row, an update has to
 * name the stored revision, counters never go down, and setup is refused when a key
 * already exists. The rules themselves are tested on Postgres in `supabase/tests/`.
 *
 * Make it inside `vi.hoisted`, so `vi.resetModules()` does not make a second one:
 *
 *   const { server } = await vi.hoisted(async () => {
 *     const { createVaultServer } = await import('../test/accountVaultServer');
 *     return { server: createVaultServer() };
 *   });
 *   vi.mock('../lib/supabase', () => ({ supabase: server.client }));
 */

import { vi } from 'vitest';

type Data = Record<string, unknown>;
interface Row { data: Data; revision: number }

export interface VaultWrite {
  kind: 'insert' | 'update';
  data: Data;
  /** The new revision an update asks for, and the one it filters on. */
  revision?: number;
  expected?: number;
  userId?: string;
}

interface Answer { data: (Row & { user_id?: string }) | null; error: { message: string; code: string } | null }

/** What migration B leaves in `user_metadata`. A client that still reads it cannot unlock. */
export const MOVED_METADATA = { encryption_salt: 'moved', vault: { version: 2 } };

const COUNTERS = [['vault', 'wrapVersion'], ['vault', 'keyCheckVersion'], ['vault', 'recoveryWrap', 'recoveryVersion']];
const at = (data: unknown, path: string[]): unknown =>
  path.reduce<unknown>((value, key) => (value as Data | null | undefined)?.[key], data);

const refused = (message: string, code = '23514'): Answer => ({ data: null, error: { message, code } });

export function createVaultServer() {
  const rows = new Map<string, Row>();
  const account = { id: 'user-1', email: 'writer@example.com', user_metadata: {} as Data };
  let minWebVersion = 1;

  const apply = (write: VaultWrite): Answer => {
    const stored = rows.get(account.id);
    const salt = write.data.encryption_salt;
    if (typeof salt !== 'string' || salt === '' || salt === 'moved' || JSON.stringify(write.data).length > 16384) {
      return refused('new row for relation "account_vaults" violates check constraint "account_vaults_shape"');
    }
    if (write.kind === 'insert') {
      if (stored) return refused('duplicate key value violates unique constraint "account_vaults_pkey"', '23505');
      if (account.user_metadata.encryption_salt != null || account.user_metadata.vault != null) {
        return refused('account_vaults: this account already has a key in user_metadata');
      }
      rows.set(account.id, { data: structuredClone(write.data), revision: 1 });
    } else {
      // Row level security and the revision filter: no match is no row, not an error.
      if (!stored || write.userId !== account.id || write.expected !== stored.revision) return { data: null, error: null };
      if (write.revision !== stored.revision + 1) return refused('account_vaults: stale revision');
      if (stored.data.vault && !write.data.vault) return refused('account_vaults: the vault cannot be removed');
      for (const path of COUNTERS) {
        const before = at(stored.data, path);
        const after = at(write.data, path);
        if (typeof before === 'number' && !(typeof after === 'number' && after >= before)) {
          return refused(`account_vaults: ${path.at(-1)} cannot go down`);
        }
      }
      rows.set(account.id, { data: structuredClone(write.data), revision: write.revision });
    }
    // Only the insert asks for the account it landed in.
    const owner = write.kind === 'insert' ? { user_id: account.id } : {};
    return { data: { ...owner, ...structuredClone(rows.get(account.id)!) }, error: null };
  };

  const select = (userId: string): Answer => ({
    data: userId === account.id ? structuredClone(rows.get(userId) ?? null) : null,
    error: null,
  });

  /** Every write that reached the server. Override once to fail one, or to lose its answer. */
  const write = vi.fn<(write: VaultWrite) => Promise<Answer>>();
  const read = vi.fn<(userId: string) => Promise<Answer>>();
  const getUser = vi.fn();
  /** The marker write: the token's account, and the fields. */
  const updateUser = vi.fn<(id: string, fields: Data) => Promise<Response>>();
  const getSession = async () => ({
    data: { session: { access_token: account.id, user: structuredClone(account) } }, error: null,
  });
  /** The one direct request the vault code makes, `PUT /auth/v1/user`. */
  const authFetch = async (url: string, init: { method: string; headers: Record<string, string>; body: string }) => {
    if (init.method !== 'PUT' || !String(url).endsWith('/auth/v1/user')) throw new Error(`unexpected request: ${url}`);
    return updateUser(init.headers.Authorization.replace('Bearer ', ''), (JSON.parse(init.body) as { data: Data }).data);
  };

  const from = (table: string) => {
    if (table === 'schema_version') {
      return {
        select: () => ({
          maybeSingle: async () => ({ data: { min_web_version: minWebVersion }, error: null }),
        }),
      };
    }
    if (table !== 'account_vaults') throw new Error(`unexpected table: ${table}`);
    return {
      select: () => ({ eq: (_column: string, userId: string) => ({ maybeSingle: () => read(userId) }) }),
      insert: ({ data }: { data: Data }) => ({ select: () => ({ single: () => write({ kind: 'insert', data }) }) }),
      update: ({ data, revision }: Row) => ({
        eq: (_userColumn: string, userId: string) => ({
          eq: (_revisionColumn: string, expected: number) => ({
            select: () => ({ maybeSingle: () => write({ kind: 'update', data, revision, expected, userId }) }),
          }),
        }),
      }),
    };
  };

  return {
    client: { auth: { getUser, getSession }, from },
    ownTable: (_userId: string, table: string) => from(table),
    account,
    write,
    read,
    getUser,
    updateUser,
    apply,
    select,
    /** The signed-in user, as the auth context hands it over. */
    user: () => structuredClone(account),
    /** The row's fields. Assigning them is another device's write: the revision moves. */
    get data(): Data { return rows.get(account.id)?.data ?? {}; },
    set data(data: Data) {
      rows.set(account.id, { data: structuredClone(data), revision: (rows.get(account.id)?.revision ?? 0) + 1 });
    },
    get revision(): number { return rows.get(account.id)?.revision ?? 0; },
    get minWebVersion(): number { return minWebVersion; },
    set minWebVersion(value: number) { minWebVersion = value; },
    /** Sign in as `id`. With `data` the account is set up; without, it is new. */
    reset(id: string, data?: Data) {
      minWebVersion = 1;
      rows.clear();
      account.id = id;
      account.user_metadata = data ? structuredClone(MOVED_METADATA) : {};
      if (data) rows.set(id, { data: structuredClone(data), revision: 1 });
      write.mockReset().mockImplementation(async (sent) => apply(sent));
      read.mockReset().mockImplementation(async (userId) => select(userId));
      updateUser.mockReset().mockImplementation(async (tokenOwner, fields) => {
        if (tokenOwner === account.id) Object.assign(account.user_metadata, structuredClone(fields));
        return new Response('{}', { status: 200 });
      });
      vi.stubGlobal('fetch', authFetch);
      getUser.mockReset().mockImplementation(async () => ({ data: { user: structuredClone(account) }, error: null }));
    },
  };
}

/** Drop the device's copy of the row, so the next launch waits for the server's. */
export function forgetVaultCopies(): void {
  const keys = Array.from({ length: localStorage.length }, (_, i) => localStorage.key(i) ?? '');
  for (const key of keys) {
    if (key.endsWith('-vault-copy')) localStorage.removeItem(key);
  }
}
