/**
 * What the database tests share: a database of their own, connections that act as each
 * Supabase role, and fake accounts. Nothing here is real account data.
 */

import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { after, before } from 'node:test';
import pg from 'pg';

const adminUrl = process.env.TEST_DATABASE_URL;
if (!adminUrl) throw new Error('Set TEST_DATABASE_URL to a local Postgres server.');
// It creates roles and drops databases. Never point it at a real project.
if (!['localhost', '127.0.0.1', '[::1]'].includes(new URL(adminUrl).hostname)) {
  throw new Error('TEST_DATABASE_URL must be a local server.');
}

export const sql = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');
const STAND_IN = sql('tests/supabase-stand-in.sql');
const SCHEMA_VERSION = sql('migrations/add_schema_version.sql');
export const MIGRATION = sql('migrations/add_account_vaults.sql');
export const VERIFY = sql('migrations/verify_migration_state.sql');

export const CHECK_VIOLATION = '23514';
export const UNIQUE_VIOLATION = '23505';
export const NOT_ALLOWED = '42501';

let admin;
before(async () => {
  admin = new pg.Client({ connectionString: adminUrl });
  await admin.connect();
});
after(() => admin.end());

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/** A fresh database with the stand-in and `schema_version`. Dropped after the test. */
export async function freshDatabase(t, { migrate = true, accounts = {} } = {}) {
  const name = `vaults_${randomUUID().replaceAll('-', '')}`;
  await admin.query(`CREATE DATABASE ${name}`);
  const url = new URL(adminUrl);
  url.pathname = `/${name}`;
  const open = [];
  const connect = async () => {
    const client = new pg.Client({ connectionString: url.href });
    await client.connect();
    open.push(client);
    return client;
  };
  t.after(async () => {
    await Promise.all(open.map((client) => client.end()));
    await admin.query(`DROP DATABASE ${name} WITH (FORCE)`);
  });

  const owner = await connect();
  await owner.query(STAND_IN);
  // From here on, as the Supabase SQL editor runs a migration: not a superuser.
  await owner.query('SET SESSION AUTHORIZATION sql_editor');
  await owner.query(SCHEMA_VERSION);
  for (const [id, metadata] of Object.entries(accounts)) await addUser(owner, id, metadata);
  if (migrate) await owner.query(MIGRATION);

  /** A connection that acts as PostgREST does for this role and user. */
  const as = async (role, userId = null) => {
    const client = await connect();
    await client.query(`SELECT set_config('request.jwt.claims', $1, false)`, [
      JSON.stringify(userId ? { sub: userId, role } : { role }),
    ]);
    await client.query(`SET ROLE ${role}`);
    return client;
  };
  /** `superuser` is for what no Supabase role can do, such as breaking a write on purpose. */
  return { owner, as, superuser: connect, device: (userId) => as('authenticated', userId) };
}

export const addUser = (owner, id, metadata) =>
  owner.query('INSERT INTO auth.users (id, raw_user_meta_data) VALUES ($1, $2)', [id, metadata]);

export const legacyFields = (tag = 'a') => ({
  encryption_salt: `salt-${tag}`,
  encryption_key_check: `check-${tag}`,
  encryption_key_check_iv: `iv-${tag}`,
  encryption_key_check_version: 2,
  encryption_version: 1,
});

export const vaultFields = (tag = 'a', vault = {}) => ({
  ...legacyFields(tag),
  vault: {
    version: 1,
    wrapVersion: 1,
    kekSalt: `kek-${tag}`,
    wrappedKey: `wrapped-${tag}`,
    wrapIv: `wrap-iv-${tag}`,
    keyCheck: `vault-check-${tag}`,
    keyCheckIv: `vault-check-iv-${tag}`,
    keyCheckVersion: 1,
    migratedAt: '2026-11-08T00:00:00.000Z',
    recoveryWrap: { version: 1, recoveryVersion: 1, wrappedKey: `recovery-${tag}`, wrapIv: 'r', createdAt: 'c' },
    ...vault,
  },
});

export const setUp = (client, data) =>
  client.query('INSERT INTO public.account_vaults (data) VALUES ($1) RETURNING revision', [data]);

/** The write every client makes: filtered on the revision it read, sending the next one. */
export const write = (client, userId, revision, data) =>
  client.query(
    `UPDATE public.account_vaults SET data = $1, revision = $2
     WHERE user_id = $3 AND revision = $4 RETURNING revision`,
    [data, revision + 1, userId, revision]
  );

export const readRow = async (client, userId) =>
  (await client.query('SELECT * FROM public.account_vaults WHERE user_id = $1', [userId])).rows[0];

export const refused = (promise, code, message) =>
  assert.rejects(promise, (error) => {
    assert.equal(error.code, code, error.message);
    if (message) assert.match(error.message, message);
    return true;
  });

/** Wait until a second connection is really stuck behind the first one's lock. */
export async function untilBlocked(owner) {
  for (let i = 0; i < 200; i += 1) {
    const { rows } = await owner.query(
      `SELECT 1 FROM pg_stat_activity
       WHERE datname = current_database() AND wait_event_type = 'Lock'`
    );
    if (rows.length > 0) return;
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
  throw new Error('The second connection never waited: the race was not a race.');
}
