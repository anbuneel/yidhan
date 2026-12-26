/**
 * Migration B, its preflight and its undo against a real Postgres (item 136).
 *
 *   TEST_DATABASE_URL=postgres://postgres:postgres@localhost:5432/postgres npm run test:db
 *
 * T numbers are the design's: docs/plans/2026-12-21-vault-table-design.md. The accounts that
 * are really unlocked come from the shared vectors, which the Swift and Kotlin tests open too.
 */

import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { after, before, describe, test } from 'node:test';
import {
  MIGRATION as MIGRATION_A, NOT_ALLOWED, VERIFY,
  addUser, freshDatabase, legacyFields, readRow, refused, setUp, sql, untilBlocked, vaultFields, write,
} from './kit.mjs';

const MIGRATION_B = sql('migrations/remove_old_vault_copies.sql');
const UNDO = sql('undo_remove_old_vault_copies.sql');
const PREFLIGHT = sql('vault_copies_preflight.sql');

const MARKER = { encryption_salt: 'moved', vault: { version: 2 } };
const NEEDS_A_LOOK = /account\(s\) need a look first\. Nothing was changed/;

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

const setMetadata = (client, id, metadata) =>
  client.query('UPDATE auth.users SET raw_user_meta_data = $1 WHERE id = $2', [JSON.stringify(metadata), id]);

const metadataOf = async (client, id) =>
  (await client.query('SELECT raw_user_meta_data AS m FROM auth.users WHERE id = $1', [id])).rows[0]?.m;

/** Everything any of the scripts could change, for "nothing changed". */
async function everything(client) {
  const read = async (query) => (await client.query(query)).rows;
  return {
    users: await read('SELECT * FROM auth.users ORDER BY id'),
    rows: await read('SELECT * FROM public.account_vaults ORDER BY user_id'),
    snapshot: await read('SELECT * FROM public.account_vaults_snapshot ORDER BY user_id'),
    version: await read('SELECT * FROM public.schema_version'),
  };
}

/** Runs a script that must stop, and checks that it left everything as it was. */
async function stops(owner, script, message) {
  const start = await everything(owner);
  await assert.rejects(owner.query(script), message);
  await owner.query('ROLLBACK');
  assert.deepEqual(await everything(owner), start);
}

const preflight = async (client) =>
  new Map((await client.query(PREFLIGHT)).rows.map((row) => [row.user_id, row]));

/** A statement in the preflight's header, as the owner pastes it. */
const paste = (heading, client, id) => client.query(
  PREFLIGHT.split(`-- ${heading}`)[1].split(/^--$/m)[1].split('\n\n')[0].replace(/^--   /gm, '').replace('USER-ID', id)
);
const settle = (client, id) => paste('TO SETTLE', client, id);
const takeOldCopy = (client, id) => paste('TO TAKE THE OLD COPY INSTEAD', client, id);

const later = async (client) => Object.fromEntries((await client.query(VERIFY)).rows
  .filter((row) => /old vault copies/.test(row.check_name))
  .map((row) => [row.check_name.startsWith('snapshot') ? 'snapshot' : 'copies', row.status]));

/** An account in each state that stops migration B. The database needs migration A first. */
const BLOCKERS = {
  'no row': (owner, id) => addUser(owner, id, vaultFields('late')),
  differs: async (owner, id) => {
    await addUser(owner, id, vaultFields());
    await owner.query(MIGRATION_A);
    await setMetadata(owner, id, vaultFields('a', { wrapVersion: 2, wrappedKey: 'SECRET-new-wrap' }));
  },
  'second key': async (owner, id, device) => {
    await addUser(owner, id, {});
    await setUp(await device(id), vaultFields('first'));
    await setMetadata(owner, id, vaultFields('SECRET-second'));
  },
  'marker changed': async (owner, id, device) => {
    await addUser(owner, id, {});
    await setUp(await device(id), vaultFields('first'));
    await setMetadata(owner, id, { ...MARKER, vault: vaultFields('SECRET').vault });
  },
  'no usable key': (owner, id) => addUser(owner, id, MARKER),
};

// ---------------------------------------------------------------------------

test('the three scripts share one classification', () => {
  const shared = (script) => script.match(/^-- The next lines, to "end[\s\S]*?^-- end of the shared part$/m)[0];
  assert.equal(shared(MIGRATION_B), shared(PREFLIGHT));
  assert.equal(shared(UNDO), shared(PREFLIGHT));
});

describe('migration B', () => {
  test('leaves the marker, and every other field, row and snapshot as it was', async (t) => {
    const accounts = {
      [randomUUID()]: { ...vaultFields('wrapped'), full_name: 'Zoë “Z” O’Neil', avatar_url: 'x', nested: { a: [1, null] } },
      [randomUUID()]: { ...legacyFields('legacy'), full_name: 'B' },
      [randomUUID()]: { ...legacyFields('unreadable'), vault: { version: 7, future: { deep: [1, null, 'é'] } } },
      [randomUUID()]: { ...legacyFields('malformed'), vault: 'not an object' },
      [randomUUID()]: { ...legacyFields('null'), vault: null },
    };
    const notSetUp = { [randomUUID()]: null, [randomUUID()]: {}, [randomUUID()]: { full_name: 'New' } };
    const { owner } = await freshDatabase(t, { accounts: { ...accounts, ...notSetUp } });
    const start = await everything(owner);

    const results = await owner.query(MIGRATION_B);

    assert.deepEqual(results.at(-1).rows[0], { rows: '5', markers: '5', old_copies: '0' });
    for (const [id, metadata] of Object.entries(accounts)) {
      const kept = Object.fromEntries(Object.entries(metadata).filter(([key]) => !/^encryption_|^vault$/.test(key)));
      assert.deepEqual(await metadataOf(owner, id), { ...kept, ...MARKER });
    }
    for (const [id, metadata] of Object.entries(notSetUp)) assert.deepEqual(await metadataOf(owner, id), metadata);
    const end = await everything(owner);
    assert.deepEqual({ ...end, users: null }, { ...start, users: null });
  });

  test('T8: runs after a new client changed a vault, and the row keeps the change', async (t) => {
    const user = randomUUID();
    const { owner, device } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    const next = vaultFields('changed', { wrapVersion: 2 });
    await write(await device(user), user, 1, next);
    await owner.query(MIGRATION_B);
    const row = await readRow(owner, user);
    assert.deepEqual([row.data, row.revision], [next, '2']);
    assert.deepEqual(await metadataOf(owner, user), MARKER);
    // The row still takes the next write.
    assert.equal((await write(await device(user), user, 2, next)).rowCount, 1);
  });

  test('takes an account set up on a new client, with its marker or with the marker lost', async (t) => {
    const [marked, lost, empty, jsonNull] = Array.from({ length: 4 }, randomUUID);
    const { owner, device } = await freshDatabase(t, {
      accounts: { [marked]: { full_name: 'A' }, [lost]: { full_name: 'B' }, [empty]: null, [jsonNull]: {} },
    });
    // The auth server writes an empty map as a JSON null.
    await setMetadata(owner, jsonNull, null);
    for (const id of [marked, lost, empty, jsonNull]) await setUp(await device(id), vaultFields(id));
    await setMetadata(owner, marked, { full_name: 'A', ...MARKER });

    await owner.query(MIGRATION_B);

    assert.deepEqual(await metadataOf(owner, marked), { full_name: 'A', ...MARKER });
    assert.deepEqual(await metadataOf(owner, lost), { full_name: 'B', ...MARKER });
    assert.deepEqual(await metadataOf(owner, empty), MARKER);
    assert.deepEqual(await metadataOf(owner, jsonNull), MARKER);
  });

  for (const [finding, make] of Object.entries(BLOCKERS)) {
    test(`T7: stops with nothing changed for one account: ${finding}`, async (t) => {
      const [fine, bad] = [randomUUID(), randomUUID()];
      const { owner, device } = await freshDatabase(t, { accounts: { [fine]: vaultFields('fine') } });
      await make(owner, bad, device);
      await stops(owner, MIGRATION_B, NEEDS_A_LOOK);
      assert.deepEqual(await metadataOf(owner, fine), vaultFields('fine'));
    });
  }

  test('T7: a changed key check alone is a difference, and a changed name is not', async (t) => {
    const user = randomUUID();
    const { owner } = await freshDatabase(t, { accounts: { [user]: { ...legacyFields(), full_name: 'Old' } } });
    await setMetadata(owner, user, { ...legacyFields(), encryption_key_check: 'upgraded', full_name: 'Old' });
    await stops(owner, MIGRATION_B, NEEDS_A_LOOK);
    await setMetadata(owner, user, { ...legacyFields(), full_name: 'New' });
    await owner.query(MIGRATION_B);
    assert.deepEqual(await metadataOf(owner, user), { full_name: 'New', ...MARKER });
  });

  test('stops when a row and its old copy are both gone but the snapshot has the key', async (t) => {
    const user = randomUUID();
    const { owner } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    await owner.query('DELETE FROM public.account_vaults');
    await setMetadata(owner, user, {});
    await stops(owner, MIGRATION_B, NEEDS_A_LOOK);
    await owner.query(MIGRATION_A);
    assert.deepEqual((await readRow(owner, user)).data, vaultFields());
  });

  test('a second run changes nothing', async (t) => {
    const user = randomUUID();
    const { owner } = await freshDatabase(t, { accounts: { [user]: { ...vaultFields(), full_name: 'A' } } });
    await owner.query(MIGRATION_B);
    const once = await everything(owner);
    await owner.query(MIGRATION_B);
    assert.deepEqual(await everything(owner), once);
    // Migration A again does not take the marker for a key.
    await owner.query(MIGRATION_A);
    assert.deepEqual(await everything(owner), once);
  });

  test('without migration A, or with the snapshot dropped, it says so and changes nothing', async (t) => {
    const user = randomUUID();
    const { owner } = await freshDatabase(t, { migrate: false, accounts: { [user]: vaultFields() } });
    for (const script of [MIGRATION_B, UNDO]) {
      await assert.rejects(owner.query(script), /Migration A \(add_account_vaults\.sql\) has not run/);
      await owner.query('ROLLBACK');
    }
    await owner.query(MIGRATION_A);
    await owner.query('DROP TABLE public.account_vaults_snapshot');
    for (const script of [MIGRATION_B, UNDO]) {
      await assert.rejects(owner.query(script), /account_vaults_snapshot was dropped/);
      await owner.query('ROLLBACK');
    }
    assert.deepEqual(await metadataOf(owner, user), vaultFields());
  });

  test('the line that drops the snapshot works, and the clients do not notice', async (t) => {
    const user = randomUUID();
    const { owner, device } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    await owner.query(MIGRATION_B);
    await owner.query(MIGRATION_B.match(/^--\s+(DROP TABLE public\.account_vaults_snapshot;)$/m)[1]);
    assert.equal((await write(await device(user), user, 1, vaultFields('b', { wrapVersion: 2 }))).rowCount, 1);
    assert.deepEqual(await later(owner), { copies: 'applied', snapshot: 'applied' });
  });
});

describe('something happens while it runs', () => {
  test('an error on the second account undoes the first', async (t) => {
    const users = [randomUUID(), randomUUID(), randomUUID()];
    const { owner, superuser } = await freshDatabase(t, {
      accounts: Object.fromEntries(users.map((id) => [id, vaultFields(id)])),
    });
    await (await superuser()).query(`
      CREATE SEQUENCE auth.writes;
      GRANT ALL ON SEQUENCE auth.writes TO PUBLIC;
      CREATE FUNCTION auth.break_second() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF nextval('auth.writes') = 2 THEN RAISE EXCEPTION 'broken on purpose'; END IF;
        RETURN NEW;
      END $$;
      CREATE TRIGGER break_second BEFORE UPDATE ON auth.users FOR EACH ROW EXECUTE FUNCTION auth.break_second();`);
    await stops(owner, MIGRATION_B, /broken on purpose/);
    // Third write onwards passes, so a second run finishes.
    await owner.query(MIGRATION_B);
    for (const id of users) assert.deepEqual(await metadataOf(owner, id), MARKER);
  });

  for (const [name, script] of [['migration B', MIGRATION_B], ['the undo', UNDO]]) {
    test(`a connection lost before the commit of ${name} leaves nothing behind`, async (t) => {
      const user = randomUUID();
      const { owner, superuser } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
      if (script === UNDO) await owner.query(MIGRATION_B);
      const start = await everything(owner);

      const lost = await superuser();
      lost.on('error', () => {});
      await lost.query('SET SESSION AUTHORIZATION sql_editor');
      const { pid } = (await lost.query('SELECT pg_backend_pid() AS pid')).rows[0];
      await lost.query(script.split('\nCOMMIT;')[0]);
      assert.notDeepEqual(await metadataOf(lost, user), await metadataOf(owner, user));
      await (await superuser()).query('SELECT pg_terminate_backend($1)', [pid]);

      assert.deepEqual(await everything(owner), start);
      await owner.query(script);
      assert.notDeepEqual((await everything(owner)).users, start.users);
    });
  }

  test('an account that is deleted meanwhile, and a name that is changed meanwhile', async (t) => {
    const [deleted, renamed] = [randomUUID(), randomUUID()];
    const { owner, as } = await freshDatabase(t, {
      accounts: { [deleted]: vaultFields('gone'), [renamed]: { ...vaultFields('kept'), full_name: 'Old' } },
    });
    const auth = await as('supabase_auth_admin');
    const watcher = await as('sql_editor');
    await auth.query('BEGIN');
    await auth.query('DELETE FROM auth.users WHERE id = $1', [deleted]);
    await setMetadata(auth, renamed, { ...vaultFields('kept'), full_name: 'New' });
    const running = owner.query(MIGRATION_B);
    await untilBlocked(watcher);
    await auth.query('COMMIT');
    await running;

    assert.equal(await metadataOf(owner, deleted), undefined);
    assert.equal(await readRow(owner, deleted), undefined);
    assert.deepEqual(await metadataOf(owner, renamed), { full_name: 'New', ...MARKER });
  });

  test('a lock that is never released stops it, and nobody is kept waiting', async (t) => {
    const user = randomUUID();
    const { owner, as } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    const auth = await as('supabase_auth_admin');
    await auth.query('BEGIN');
    await setMetadata(auth, user, { ...vaultFields(), full_name: 'New' });
    const quick = MIGRATION_B.replace("lock_timeout = '10s'", "lock_timeout = '100ms'");
    assert.notEqual(quick, MIGRATION_B);
    await stops(owner, quick, /lock timeout/);
  });

  test('a sign-in that writes the old copy back: verify says so, and a second run settles it', async (t) => {
    const user = randomUUID();
    const { owner, as } = await freshDatabase(t, { accounts: { [user]: { ...vaultFields(), full_name: 'A' } } });
    const auth = await as('supabase_auth_admin');
    // The auth server reads the whole column, merges in memory, and writes the whole column.
    const inMemory = await metadataOf(auth, user);
    await owner.query(MIGRATION_B);
    assert.equal((await later(owner)).copies, 'applied');
    await setMetadata(auth, user, { ...inMemory, avatar_url: 'new' });
    assert.equal((await later(owner)).copies, 'waiting for migration B');
    await owner.query(MIGRATION_B);
    assert.deepEqual(await metadataOf(owner, user), { full_name: 'A', avatar_url: 'new', ...MARKER });
    assert.equal((await later(owner)).copies, 'applied');
  });

  test('a role that row level security applies to gets an error, not an empty success', async (t) => {
    const user = randomUUID();
    const { owner, superuser } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    const limited = `limited_${randomUUID().replaceAll('-', '')}`;
    const root = await superuser();
    await root.query(`CREATE ROLE ${limited}`);
    await root.query(`GRANT USAGE ON SCHEMA auth TO ${limited}; GRANT ALL ON auth.users, public.account_vaults, public.account_vaults_snapshot TO ${limited}`);
    await root.query(`SET SESSION AUTHORIZATION ${limited}`);
    await assert.rejects(root.query(MIGRATION_B), /row-level security/);
    await root.query('ROLLBACK; RESET SESSION AUTHORIZATION');
    await root.query(`DROP OWNED BY ${limited}; DROP ROLE ${limited}`);
    assert.deepEqual(await metadataOf(owner, user), vaultFields());
  });

  test('no client role can run it', async (t) => {
    const user = randomUUID();
    const { as } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    for (const role of ['anon', 'authenticated', 'service_role']) {
      const client = await as(role, user);
      await refused(client.query(MIGRATION_B), NOT_ALLOWED);
      await client.query('ROLLBACK');
    }
  });
});

describe('the preflight', () => {
  /** One account in every state. */
  async function everyState(t) {
    const ids = {};
    const { owner, device, ...rest } = await freshDatabase(t);
    for (const [finding, make] of Object.entries(BLOCKERS)) {
      ids[finding] = randomUUID();
      // `differs` runs migration A again, which would give this one its row.
      if (finding !== 'no row') await make(owner, ids[finding], device);
    }
    for (const finding of ['old copy', 'marker', 'nothing there', 'not set up', 'no row']) ids[finding] = randomUUID();
    await addUser(owner, ids['old copy'], { ...vaultFields('SECRET-old'), full_name: 'SECRET-name' });
    await owner.query(MIGRATION_A);
    await addUser(owner, ids['not set up'], { full_name: 'SECRET-name' });
    for (const finding of ['marker', 'nothing there']) {
      await addUser(owner, ids[finding], {});
      await setUp(await device(ids[finding]), vaultFields('SECRET-new'));
    }
    await setMetadata(owner, ids.marker, MARKER);
    await BLOCKERS['no row'](owner, ids['no row']);
    return { ids, owner, device, ...rest };
  }

  test('names every account by its id and says what stops migration B, the stops first', async (t) => {
    const { ids, owner } = await everyState(t);
    const { rows } = await owner.query(PREFLIGHT);
    assert.equal(rows.length, Object.keys(ids).length);
    for (const [finding, id] of Object.entries(ids)) {
      const row = rows.find((candidate) => candidate.user_id === id);
      assert.equal(row.finding, finding);
      assert.equal(row.stops_migration_b, finding in BLOCKERS, finding);
      assert.equal(row.what_to_do === 'Nothing.', !(finding in BLOCKERS), finding);
    }
    assert.deepEqual(rows.map((row) => row.stops_migration_b), rows.map((_, i) => i < 5));
  });

  test('says which fields differ, and never prints what is in one', async (t) => {
    const { ids, owner } = await everyState(t);
    const found = await preflight(owner);
    assert.equal(found.get(ids.differs).fields_that_differ, 'vault.wrapVersion, vault.wrappedKey');
    assert.match(found.get(ids['second key']).fields_that_differ, /^encryption_key_check, .*encryption_salt, .*vault\.wrappedKey$/);
    assert.match(found.get(ids['marker changed']).fields_that_differ, /^vault\.\w+(, vault\.\w+)+$/);
    assert.equal(found.get(ids['old copy']).fields_that_differ, null);
    const printed = JSON.stringify([...found.values()]);
    const stored = JSON.stringify([...Object.values(vaultFields('late').vault), ...Object.values(vaultFields().vault)]);
    for (const secret of ['SECRET', ...stored.match(/[a-z-]{6,}-(?:late|a|first)\b/g)]) {
      assert.ok(!printed.includes(secret), `it printed ${secret}`);
    }
  });

  test('a second key stays a second key after it was settled and written again', async (t) => {
    const user = randomUUID();
    const { owner, device } = await freshDatabase(t);
    await BLOCKERS['second key'](owner, user, device);
    await settle(owner, user);
    await setMetadata(owner, user, vaultFields('SECRET-second', { wrapVersion: 2 }));
    assert.equal((await preflight(owner)).get(user).finding, 'second key');
    // Its key is not the row's, so the old copy may not replace the row.
    assert.equal((await takeOldCopy(owner, user)).rowCount, 0);
    assert.deepEqual((await readRow(owner, user)).data, vaultFields('first'));
  });

  test('a vault that is not an object is named whole', async (t) => {
    const user = randomUUID();
    const { owner } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    await setMetadata(owner, user, { ...legacyFields(), vault: 'text' });
    assert.equal((await preflight(owner)).get(user).fields_that_differ, 'vault');
  });

  test('writes nothing, even in a read-only transaction', async (t) => {
    const { owner } = await everyState(t);
    const start = await everything(owner);
    await owner.query('BEGIN READ ONLY');
    await owner.query(PREFLIGHT);
    await owner.query('COMMIT');
    assert.deepEqual(await everything(owner), start);
  });

  test('its advice works: each account that can be settled is, and migration B then runs', async (t) => {
    const { ids, owner } = await everyState(t);
    for (const finding of ['differs', 'second key', 'marker changed']) {
      await stops(owner, MIGRATION_B, NEEDS_A_LOOK);
      const row = await readRow(owner, ids[finding]);
      const settled = await settle(owner, ids[finding]);
      assert.deepEqual(settled.rows, [{ user_id: ids[finding] }]);
      assert.equal((await preflight(owner)).get(ids[finding]).finding, 'old copy');
      assert.deepEqual(await readRow(owner, ids[finding]), row);
    }
    await owner.query(MIGRATION_A);
    assert.equal((await preflight(owner)).get(ids['no row']).finding, 'old copy');
    await stops(owner, MIGRATION_B, /^error: 1 account/);
    await owner.query('DELETE FROM auth.users WHERE id = $1', [ids['no usable key']]);
    await owner.query(MIGRATION_B);
    for (const row of (await preflight(owner)).values()) {
      assert.equal(row.finding, row.user_id === ids['not set up'] ? 'not set up' : 'marker');
    }
  });

  test('the settling statement does nothing for an account with no row, or with the id forgotten', async (t) => {
    const user = randomUUID();
    const { owner } = await freshDatabase(t);
    await addUser(owner, user, vaultFields());
    assert.equal((await settle(owner, user)).rowCount, 0);
    await assert.rejects(settle(owner, 'USER-ID'), /invalid input syntax for type uuid/);
    assert.equal((await preflight(owner)).get(user).finding, 'no row');
  });
});

describe('the undo', () => {
  test('puts the current record back, keeps the other fields, and touches no row', async (t) => {
    const [changed, legacy, fresh, none] = Array.from({ length: 4 }, randomUUID);
    const { owner, device } = await freshDatabase(t, {
      accounts: {
        [changed]: { ...vaultFields(), full_name: 'A' }, [legacy]: legacyFields('l'),
        [fresh]: { full_name: 'F' }, [none]: { full_name: 'N' },
      },
    });
    const next = { ...vaultFields('changed', { wrapVersion: 2 }), full_name: 'not a key field' };
    await write(await device(changed), changed, 1, next);
    await setUp(await device(fresh), vaultFields('fresh'));
    await owner.query(MIGRATION_B);
    await setMetadata(owner, changed, { ...(await metadataOf(owner, changed)), full_name: 'Renamed since' });
    const start = await everything(owner);

    const results = await owner.query(UNDO);

    assert.deepEqual(results.at(-1).rows[0], { rows: '3', restored: '3', markers_left: '0' });
    assert.deepEqual(await metadataOf(owner, changed), { ...next, full_name: 'Renamed since' });
    assert.deepEqual(await metadataOf(owner, legacy), legacyFields('l'));
    assert.deepEqual(await metadataOf(owner, fresh), { ...vaultFields('fresh'), full_name: 'F' });
    assert.deepEqual(await metadataOf(owner, none), { full_name: 'N' });
    const end = await everything(owner);
    assert.deepEqual([end.rows, end.version], [start.rows, start.version]);
  });

  test('runs twice, brings a later change over, and migration B runs again after it', async (t) => {
    const user = randomUUID();
    const { owner, device } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    await owner.query(MIGRATION_B);
    await owner.query(UNDO);
    const next = vaultFields('later', { wrapVersion: 2 });
    await write(await device(user), user, 1, next);
    await owner.query(UNDO);
    assert.deepEqual(await metadataOf(owner, user), next);
    await owner.query(MIGRATION_B);
    assert.deepEqual(await metadataOf(owner, user), MARKER);
    assert.deepEqual((await readRow(owner, user)).data, next);
  });

  test('works between A and B, when a vault has changed since A', async (t) => {
    const user = randomUUID();
    const { owner, device } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    const next = vaultFields('changed', { wrapVersion: 2 });
    await write(await device(user), user, 1, next);
    await owner.query(UNDO);
    assert.deepEqual(await metadataOf(owner, user), next);
  });

  for (const finding of ['differs', 'second key', 'marker changed']) {
    test(`stops rather than destroy a key: ${finding}`, async (t) => {
      const [fine, bad] = [randomUUID(), randomUUID()];
      const { owner, device } = await freshDatabase(t, { accounts: { [fine]: vaultFields() } });
      await BLOCKERS[finding](owner, bad, device);
      await stops(owner, UNDO, /1 account\(s\) hold a key in user_metadata that this would destroy/);
    });
  }

  test('leaves an account that an old client set up alone', async (t) => {
    const user = randomUUID();
    const { owner } = await freshDatabase(t);
    await addUser(owner, user, vaultFields('old client'));
    await owner.query(UNDO);
    assert.deepEqual(await metadataOf(owner, user), vaultFields('old client'));
    assert.equal(await readRow(owner, user), undefined);
  });

  test('to move again after old clients wrote, while phones still write the table', async (t) => {
    const [onOldWeb, onPhone, newOnPhone, lateOnWeb] = Array.from({ length: 4 }, randomUUID);
    const { owner, device } = await freshDatabase(t, {
      accounts: { [onOldWeb]: vaultFields(), [onPhone]: vaultFields(), [newOnPhone]: {} },
    });
    await owner.query(MIGRATION_B);
    await owner.query(UNDO);
    const next = { ...vaultFields('new', { wrapVersion: 2 }), encryption_salt: 'salt-a' };
    await setMetadata(owner, onOldWeb, next);
    await write(await device(onPhone), onPhone, 1, next);
    await setUp(await device(newOnPhone), vaultFields('phone'));
    await setMetadata(owner, newOnPhone, MARKER);
    await addUser(owner, lateOnWeb, vaultFields('late'));

    const found = await preflight(owner);
    assert.deepEqual([onOldWeb, onPhone, newOnPhone, lateOnWeb].map((id) => found.get(id).finding),
      ['differs', 'old copy', 'marker', 'no row']);
    assert.equal((await takeOldCopy(owner, onOldWeb)).rows[0].user_id, onOldWeb);
    // Until migration A runs again, no client may take it for a new account.
    await refused(setUp(await device(onOldWeb), vaultFields('second')), '23514', /already has a key/);
    await owner.query(MIGRATION_A);
    await owner.query(MIGRATION_B);

    for (const [id, data] of [[onOldWeb, next], [onPhone, next], [newOnPhone, vaultFields('phone')], [lateOnWeb, vaultFields('late')]]) {
      assert.deepEqual((await readRow(owner, id)).data, data);
      assert.deepEqual(await metadataOf(owner, id), MARKER);
    }
  });
});

test('verify_migration_state.sql: waiting before, applied after, and MISSING for neither', async (t) => {
  const { owner } = await freshDatabase(t, { migrate: false, accounts: { [randomUUID()]: vaultFields() } });
  assert.deepEqual(await later(owner), { copies: 'waiting for migration B', snapshot: 'applied' });
  await owner.query(MIGRATION_A);
  const waiting = { copies: 'waiting for migration B', snapshot: 'waiting for a week after migration B' };
  assert.deepEqual(await later(owner), waiting);
  // Faults first, then what waits, then the rest.
  const { rows } = await owner.query(VERIFY);
  const rank = { MISSING: 0, applied: 2 };
  const order = rows.map((row) => rank[row.status] ?? 1);
  assert.deepEqual(order, order.toSorted());
  const late = randomUUID();
  await addUser(owner, late, { full_name: 'Signed up, no passphrase yet' });
  await owner.query(MIGRATION_B);
  assert.deepEqual(await later(owner), { ...waiting, copies: 'applied' });
  // A key beside the marker is still a key.
  await setMetadata(owner, late, { ...MARKER, vault: vaultFields().vault });
  assert.deepEqual(await later(owner), waiting);
  await setMetadata(owner, late, {});
  await owner.query(UNDO);
  assert.deepEqual(await later(owner), waiting);
});

// ---------------------------------------------------------------------------
// With real keys
// ---------------------------------------------------------------------------

describe('with real keys', () => {
  const { accounts } = JSON.parse(readFileSync(new URL('../../tests/contract-fixtures/web-vectors.json', import.meta.url), 'utf8')).vault;
  const account = (name) => accounts.find((candidate) => candidate.name === name);
  // One account before and after a new passphrase: the same key, wrapped again.
  const [before136, current] = [account('migrated'), account('rewrapped')];
  const user = current.userId;
  const passphraseOf = ({ attempts }, result) => attempts.find((attempt) => attempt.result === result).passphrase;
  const newPassphrase = passphraseOf(current, 'unlocked');
  const oldPassphrase = passphraseOf(before136, 'unlocked');

  /**
   * The web's own reader. It takes the fields as an argument, wherever they were read. The old
   * web called the same functions with `user_metadata`; #400 changed only the writes in them.
   */
  let unlock;
  let server;
  before(async () => {
    const { createServer } = await import('vite');
    server = await createServer({
      root: new URL('../..', import.meta.url).pathname,
      configFile: false, logLevel: 'error', appType: 'custom',
      server: { middlewareMode: true, hmr: false, ws: false, watch: null },
      optimizeDeps: { noDiscovery: true, include: [] },
      // Never a network client: an unlock that opens looks for a session, and finds none.
      plugins: [{
        name: 'no-supabase', enforce: 'pre',
        load: (id) => (id.endsWith('/src/lib/supabase.ts')
          ? 'export const supabase = { auth: { getSession: async () => ({ data: { session: null } }) } };' : null),
      }],
    });
    globalThis.navigator ??= { onLine: true };
    const { passphraseUnlock } = await server.ssrLoadModule('/src/services/vaultUnlock.ts');
    const { fromBase64 } = await server.ssrLoadModule('/src/lib/encryption.ts');
    const { copyMasterKey } = await server.ssrLoadModule('/src/lib/vaultKey.ts');
    unlock = async (passphrase, fields) => {
      const opened = await passphraseUnlock({
        passphrase, userId: user, metadata: fields, salt: fromBase64(fields.encryption_salt), store: null,
      });
      return opened && Buffer.from(copyMasterKey(opened.keys)).toString('hex');
    };
  });
  after(() => server.close());

  /** Migration A copied the old wrap, then a new client saved a new passphrase. */
  async function moved(t) {
    const { owner, device, as } = await freshDatabase(t, {
      accounts: { [user]: { ...before136.metadata, full_name: 'A' } },
    });
    await write(await device(user), user, 1, current.metadata);
    await owner.query(MIGRATION_B);
    return { owner, device, as };
  }
  const masterKey = current.attempts.find((attempt) => attempt.result === 'unlocked').masterKeyHex;

  test('T9: after the undo the old reader opens the account with the current passphrase only', async (t) => {
    assert.notEqual(newPassphrase, oldPassphrase);
    const { owner } = await moved(t);
    await owner.query(UNDO);
    const metadata = await metadataOf(owner, user);
    assert.equal(await unlock(newPassphrase, metadata), masterKey);
    assert.equal(await unlock(oldPassphrase, metadata), null);
    assert.equal(metadata.full_name, 'A');
  });

  test('T10: a fresh token holds only the marker, and the row opens the account', async (t) => {
    const { owner, device } = await moved(t);
    // The auth server copies this column into the token as `user_metadata`.
    assert.deepEqual(await metadataOf(owner, user), { full_name: 'A', some_future_field: { kept: true }, ...MARKER });
    // What the client reads is the vector itself, which the Swift and Kotlin tests open too.
    const { data } = await readRow(await device(user), user);
    assert.deepEqual(data, current.metadata);
    assert.equal(await unlock(newPassphrase, data), masterKey);
  });

  test('N5: the old reader stops at the marker before it can write or count a wrong passphrase', async (t) => {
    const { owner } = await moved(t);
    const metadata = await metadataOf(owner, user);
    await assert.rejects(unlock(newPassphrase, metadata), { name: 'InvalidCharacterError' });
  });
});
