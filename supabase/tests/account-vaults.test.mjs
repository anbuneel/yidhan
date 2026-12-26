/**
 * `add_account_vaults.sql` against a real Postgres (item 136, migration A).
 *
 * The point of the table is what happens when two devices write at once, so these use
 * two connections. Run with a local server:
 *
 *   TEST_DATABASE_URL=postgres://postgres:postgres@localhost:5432/postgres npm run test:db
 *
 * `test:db` runs the test files directly. With `node --test` in package.json, knip counts every
 * file under src/test/ as used and `lint:exports` stops checking them.
 *
 * Each test makes its own database and drops it. T and N numbers are the design's:
 * docs/plans/2026-12-21-vault-table-design.md.
 */

import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { describe, test } from 'node:test';
import {
  CHECK_VIOLATION, MIGRATION, NOT_ALLOWED, UNIQUE_VIOLATION, VERIFY,
  addUser, freshDatabase, legacyFields, readRow, refused, setUp, untilBlocked, vaultFields, write,
} from './kit.mjs';

// ---------------------------------------------------------------------------

describe('two devices write at once', () => {
  test('T1: at the same revision one lands and the other changes no row', async (t) => {
    const user = randomUUID();
    const { owner, device } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    const [one, two] = [await device(user), await device(user)];

    await one.query('BEGIN');
    const first = await write(one, user, 1, vaultFields('one', { wrapVersion: 2 }));
    const second = write(two, user, 1, vaultFields('two', { wrapVersion: 2 }));
    await untilBlocked(owner);
    await one.query('COMMIT');

    assert.equal(first.rowCount, 1);
    assert.equal((await second).rowCount, 0);
    const row = await readRow(owner, user);
    assert.equal(row.revision, '2');
    assert.equal(row.data.vault.wrappedKey, 'wrapped-one');
  });

  test('T1: the loser succeeds when the first write is rolled back', async (t) => {
    const user = randomUUID();
    const { owner, device } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    const [one, two] = [await device(user), await device(user)];

    await one.query('BEGIN');
    await write(one, user, 1, vaultFields('one', { wrapVersion: 2 }));
    const second = write(two, user, 1, vaultFields('two', { wrapVersion: 2 }));
    await untilBlocked(owner);
    await one.query('ROLLBACK');

    assert.equal((await second).rowCount, 1);
    assert.equal((await readRow(owner, user)).data.vault.wrappedKey, 'wrapped-two');
  });

  test('T2: a new recovery key does not land over a passphrase change', async (t) => {
    const user = randomUUID();
    const start = vaultFields();
    const { owner, device } = await freshDatabase(t, { accounts: { [user]: start } });
    const [passphrase, recovery] = [await device(user), await device(user)];

    // The recovery key leaves wrapVersion alone, so a condition on that would miss this.
    const newRecovery = structuredClone(start);
    newRecovery.vault.recoveryWrap = { ...start.vault.recoveryWrap, recoveryVersion: 2, wrappedKey: 'new' };

    await passphrase.query('BEGIN');
    await write(passphrase, user, 1, vaultFields('changed', { wrapVersion: 2, keyCheckVersion: 2 }));
    const second = write(recovery, user, 1, newRecovery);
    await untilBlocked(owner);
    await passphrase.query('COMMIT');

    assert.equal((await second).rowCount, 0);
    assert.equal((await readRow(owner, user)).data.vault.wrappedKey, 'wrapped-changed');
  });

  test('T3: the second device to set up an account gets 23505 and the first key stays', async (t) => {
    const user = randomUUID();
    const { owner, device } = await freshDatabase(t, { accounts: { [user]: { full_name: 'A' } } });
    const [one, two] = [await device(user), await device(user)];

    await one.query('BEGIN');
    await setUp(one, vaultFields('one'));
    const second = setUp(two, vaultFields('two'));
    const outcome = refused(second, UNIQUE_VIOLATION);
    await untilBlocked(owner);
    await one.query('COMMIT');

    await outcome;
    assert.equal((await readRow(owner, user)).data.vault.wrappedKey, 'wrapped-one');
  });

  test('T3: a copied account answers 23505 too, though user_metadata still has its salt', async (t) => {
    const user = randomUUID();
    const { owner, device } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    await refused(setUp(await device(user), vaultFields('two')), UNIQUE_VIOLATION);
    assert.equal((await readRow(owner, user)).data.vault.wrappedKey, 'wrapped-a');
  });
});

describe('who may do what', () => {
  test('a new account sets itself up, reads its row and writes the next revision', async (t) => {
    const user = randomUUID();
    const { device } = await freshDatabase(t, { accounts: { [user]: { full_name: 'A' } } });
    const client = await device(user);
    assert.equal((await setUp(client, vaultFields())).rows[0].revision, '1');
    assert.equal((await write(client, user, 1, vaultFields('b', { wrapVersion: 2 }))).rowCount, 1);
    const row = await readRow(client, user);
    assert.deepEqual(row.data, vaultFields('b', { wrapVersion: 2 }));
    assert.ok(row.updated_at >= row.created_at);
  });

  test('an account whose user_metadata is NULL can set itself up', async (t) => {
    const user = randomUUID();
    const { device } = await freshDatabase(t, { accounts: { [user]: null } });
    assert.equal((await setUp(await device(user), vaultFields())).rowCount, 1);
  });

  test('T4: another user sees nothing and changes nothing', async (t) => {
    const [user, other] = [randomUUID(), randomUUID()];
    const { owner, device } = await freshDatabase(t, { accounts: { [user]: vaultFields(), [other]: {} } });
    const client = await device(other);
    assert.equal((await client.query('SELECT * FROM public.account_vaults')).rowCount, 0);
    assert.equal((await write(client, user, 1, vaultFields('x', { wrapVersion: 2 }))).rowCount, 0);
    await refused(
      client.query('INSERT INTO public.account_vaults (user_id, data) VALUES ($1, $2)', [user, vaultFields('x')]),
      NOT_ALLOWED
    );
    await refused(client.query('DELETE FROM public.account_vaults WHERE user_id = $1', [user]), NOT_ALLOWED);
    assert.deepEqual((await readRow(owner, user)).data, vaultFields());
  });

  for (const role of ['anon', 'service_role']) {
    test(`T4: ${role} is refused outright`, async (t) => {
      const user = randomUUID();
      const { as } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
      const client = await as(role);
      await refused(client.query('SELECT * FROM public.account_vaults'), NOT_ALLOWED);
      await refused(setUp(client, vaultFields('x')), NOT_ALLOWED);
      await refused(write(client, user, 1, vaultFields('x')), NOT_ALLOWED);
      await refused(client.query('DELETE FROM public.account_vaults'), NOT_ALLOWED);
    });
  }

  test('T4: the snapshot is closed to every client, its own account included', async (t) => {
    const user = randomUUID();
    const { as } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    for (const role of ['anon', 'authenticated', 'service_role']) {
      const client = await as(role, user);
      await refused(client.query('SELECT * FROM public.account_vaults_snapshot'), NOT_ALLOWED);
      await refused(client.query('DELETE FROM public.account_vaults_snapshot'), NOT_ALLOWED);
    }
  });

  test('T5: a client cannot delete or truncate its own row, or move it to another user', async (t) => {
    const [user, other] = [randomUUID(), randomUUID()];
    const { device } = await freshDatabase(t, { accounts: { [user]: vaultFields(), [other]: {} } });
    const client = await device(user);
    await refused(client.query('DELETE FROM public.account_vaults'), NOT_ALLOWED);
    await refused(client.query('TRUNCATE public.account_vaults'), NOT_ALLOWED);
    await refused(client.query('UPDATE public.account_vaults SET user_id = $1', [other]), NOT_ALLOWED);
    await refused(client.query('UPDATE public.account_vaults SET updated_at = now()'), NOT_ALLOWED);
  });

  test('T5: a client cannot name the user or the revision when it sets up', async (t) => {
    const user = randomUUID();
    const { device } = await freshDatabase(t, { accounts: { [user]: {} } });
    const client = await device(user);
    await refused(
      client.query('INSERT INTO public.account_vaults (user_id, data) VALUES ($1, $2)', [user, vaultFields()]),
      NOT_ALLOWED
    );
    await refused(
      client.query('INSERT INTO public.account_vaults (data, revision) VALUES ($1, 9)', [vaultFields()]),
      NOT_ALLOWED
    );
  });

  test('deleting the auth user deletes the row and the snapshot', async (t) => {
    const user = randomUUID();
    const { owner } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    await owner.query('DELETE FROM auth.users WHERE id = $1', [user]);
    assert.equal((await owner.query('SELECT 1 FROM public.account_vaults')).rowCount, 0);
    assert.equal((await owner.query('SELECT 1 FROM public.account_vaults_snapshot')).rowCount, 0);
  });
});

describe('writes the database refuses', () => {
  /** One copied account at counters 3, 3 and 3. */
  async function atThree(t) {
    const user = randomUUID();
    const data = vaultFields('a', { wrapVersion: 3, keyCheckVersion: 3 });
    data.vault.recoveryWrap.recoveryVersion = 3;
    const { owner, device } = await freshDatabase(t, { accounts: { [user]: data } });
    return { user, owner, data, client: await device(user) };
  }

  test('T5: a write that does not name its revision, or names the wrong one', async (t) => {
    const { user, owner, data, client } = await atThree(t);
    await refused(client.query('UPDATE public.account_vaults SET data = $1', [data]), CHECK_VIOLATION, /stale revision/);
    for (const revision of [1, 3, 99, null]) {
      await refused(
        client.query('UPDATE public.account_vaults SET data = $1, revision = $2', [data, revision]),
        CHECK_VIOLATION,
        /stale revision/
      );
    }
    assert.equal((await readRow(owner, user)).revision, '1');
  });

  test('T5: an upsert, which PostgREST turns into an update with no filter', async (t) => {
    const { user, owner, data, client } = await atThree(t);
    await refused(
      client.query(
        `INSERT INTO public.account_vaults (data) VALUES ($1)
         ON CONFLICT (user_id) DO UPDATE SET data = EXCLUDED.data`,
        [vaultFields('second')]
      ),
      CHECK_VIOLATION,
      /stale revision/
    );
    assert.deepEqual((await readRow(owner, user)).data, data);
  });

  for (const [name, change] of [
    ['wrapVersion', (vault) => { vault.wrapVersion = 2; }],
    ['keyCheckVersion', (vault) => { vault.keyCheckVersion = 2; }],
    ['recoveryVersion', (vault) => { vault.recoveryWrap.recoveryVersion = 2; }],
    ['recoveryVersion', (vault) => { delete vault.recoveryWrap; }],
    ['wrapVersion', (vault) => { vault.wrapVersion = '4'; }],
  ]) {
    test(`T5: ${name} going down or away (${change.toString().match(/{ (.*) }/)[1]})`, async (t) => {
      const { user, owner, data, client } = await atThree(t);
      const next = structuredClone(data);
      change(next.vault);
      await refused(write(client, user, 1, next), CHECK_VIOLATION, new RegExp(`${name} cannot go down`));
      assert.deepEqual((await readRow(owner, user)).data, data);
    });
  }

  test('T5: removing the vault', async (t) => {
    const { user, client } = await atThree(t);
    await refused(write(client, user, 1, legacyFields()), CHECK_VIOLATION, /cannot be removed/);
    await refused(write(client, user, 1, { ...legacyFields(), vault: null }), CHECK_VIOLATION, /cannot be removed/);
  });

  test('a row that is not a usable vault record', async (t) => {
    const user = randomUUID();
    const { device } = await freshDatabase(t, { accounts: { [user]: {} } });
    const client = await device(user);
    for (const data of [
      {},
      { vault: vaultFields().vault },
      { encryption_salt: null },
      { encryption_salt: 7 },
      { encryption_salt: '' },
      { encryption_salt: 'moved', vault: { version: 2 } },
      { ...legacyFields(), padding: 'x'.repeat(17_000) },
    ]) {
      await refused(setUp(client, data), CHECK_VIOLATION, /account_vaults_shape/);
    }
    await refused(
      client.query(`INSERT INTO public.account_vaults (data) VALUES ('[]'::jsonb)`),
      CHECK_VIOLATION,
      /account_vaults_shape/
    );
  });

  test('N3: setup while user_metadata still holds a salt or a vault', async (t) => {
    // An old client set these up after the copy, so there is no row.
    const [salted, vaultOnly] = [randomUUID(), randomUUID()];
    const { owner, device } = await freshDatabase(t);
    await addUser(owner, salted, vaultFields('old client'));
    await addUser(owner, vaultOnly, { vault: { version: 9 } });
    for (const user of [salted, vaultOnly]) {
      await refused(setUp(await device(user), vaultFields('new')), CHECK_VIOLATION, /already has a key/);
    }
    assert.equal((await owner.query('SELECT 1 FROM public.account_vaults')).rowCount, 0);
  });
});

describe('writes it must not refuse', () => {
  test('a first vault on a legacy account, and a first recovery key', async (t) => {
    const user = randomUUID();
    const { device } = await freshDatabase(t, { accounts: { [user]: legacyFields() } });
    const client = await device(user);
    const wrapped = vaultFields();
    delete wrapped.vault.recoveryWrap;
    assert.equal((await write(client, user, 1, wrapped)).rowCount, 1);
    assert.equal((await write(client, user, 2, vaultFields())).rowCount, 1);
  });

  test('a vault this version cannot read is carried through a legacy key-check upgrade', async (t) => {
    const user = randomUUID();
    const data = { ...legacyFields(), vault: { version: 7, wrapVersion: 'seven', future: [1, { a: null }] } };
    const { owner, device } = await freshDatabase(t, { accounts: { [user]: data } });
    const next = { ...data, encryption_key_check: 'upgraded' };
    assert.equal((await write(await device(user), user, 1, next)).rowCount, 1);
    assert.deepEqual((await readRow(owner, user)).data, next);
  });

  test('N4: a profile name change or a sign-in leaves the row alone', async (t) => {
    const user = randomUUID();
    const { owner } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    const row = await readRow(owner, user);
    await owner.query(
      `UPDATE auth.users SET raw_user_meta_data = raw_user_meta_data || '{"full_name":"New"}' WHERE id = $1`,
      [user]
    );
    assert.deepEqual(await readRow(owner, user), row);
  });
});

describe('the copy', () => {
  test('T6: every account matches field by field, and user_metadata is untouched', async (t) => {
    const accounts = {
      [randomUUID()]: { ...vaultFields('wrapped'), full_name: 'Not copied', avatar_url: 'x' },
      [randomUUID()]: legacyFields('legacy'),
      [randomUUID()]: { ...legacyFields('unknown'), vault: { version: 7, future: { deep: [1, null, 'é'] } } },
      [randomUUID()]: { ...legacyFields('malformed'), vault: 'not an object' },
      [randomUUID()]: { ...legacyFields('null'), vault: null },
      [randomUUID()]: vaultFields('extra', { fieldFromLater: { keep: true } }),
    };
    const notSetUp = { [randomUUID()]: null, [randomUUID()]: {}, [randomUUID()]: { full_name: 'New' } };
    const { owner } = await freshDatabase(t, { accounts: { ...accounts, ...notSetUp } });

    for (const [id, metadata] of Object.entries(accounts)) {
      const expected = { ...metadata };
      delete expected.full_name;
      delete expected.avatar_url;
      const row = await readRow(owner, id);
      assert.deepEqual(row.data, expected);
      assert.equal(row.revision, '1');
      const snapshot = await owner.query('SELECT data FROM public.account_vaults_snapshot WHERE user_id = $1', [id]);
      assert.deepEqual(snapshot.rows[0].data, expected);
    }
    for (const [id, metadata] of Object.entries({ ...accounts, ...notSetUp })) {
      const { rows } = await owner.query('SELECT raw_user_meta_data AS m FROM auth.users WHERE id = $1', [id]);
      assert.deepEqual(rows[0].m, metadata);
    }
    const count = await owner.query('SELECT count(*)::int AS n FROM public.account_vaults');
    assert.equal(count.rows[0].n, Object.keys(accounts).length);
  });

  for (const [name, metadata] of [
    ['a vault and no salt', { vault: vaultFields().vault }],
    ['an empty salt', { ...vaultFields(), encryption_salt: '' }],
    ['a salt that is not text', { encryption_salt: 5 }],
  ]) {
    test(`T6: stops with nothing changed for ${name}`, async (t) => {
      const { owner } = await freshDatabase(t, {
        migrate: false,
        accounts: { [randomUUID()]: vaultFields(), [randomUUID()]: metadata },
      });
      await assert.rejects(owner.query(MIGRATION), /1 account\(s\) have encryption fields but no usable/);
      await owner.query('ROLLBACK');
      const { rows } = await owner.query(
        `SELECT to_regclass('public.account_vaults') AS t, (SELECT version FROM public.schema_version) AS v`
      );
      assert.deepEqual(rows[0], { t: null, v: 1 });
    });
  }

  test('a second run keeps newer rows, adds missing accounts and changes nothing else', async (t) => {
    const [changed, late, fresh] = [randomUUID(), randomUUID(), randomUUID()];
    const { owner, device } = await freshDatabase(t, { accounts: { [changed]: vaultFields(), [fresh]: {} } });
    const next = vaultFields('changed', { wrapVersion: 2 });
    await write(await device(changed), changed, 1, next);
    await setUp(await device(fresh), vaultFields('fresh'));
    // An old client sets up one account for the first time, and another a second time.
    await addUser(owner, late, vaultFields('late'));
    await owner.query('UPDATE auth.users SET raw_user_meta_data = $1 WHERE id = $2', [vaultFields('clash'), fresh]);

    await owner.query(MIGRATION);

    assert.deepEqual((await readRow(owner, changed)).data, next);
    assert.deepEqual((await readRow(owner, late)).data, vaultFields('late'));
    assert.deepEqual((await readRow(owner, fresh)).data, vaultFields('fresh'));
    // The clash stays out of the snapshot, so migration B can still see it.
    const snapshot = await owner.query('SELECT user_id FROM public.account_vaults_snapshot');
    assert.deepEqual(new Set(snapshot.rows.map((r) => r.user_id)), new Set([changed, late]));
    // The insert trigger is back.
    const another = randomUUID();
    await addUser(owner, another, vaultFields('another'));
    await refused(setUp(await device(another), vaultFields()), CHECK_VIOLATION, /already has a key/);
  });

  test("migration B's marker is never copied as a salt", async (t) => {
    const user = randomUUID();
    const { owner } = await freshDatabase(t, {
      accounts: { [user]: { encryption_salt: 'moved', vault: { version: 2 } } },
    });
    assert.equal(await readRow(owner, user), undefined);
  });

  test('raises schema_version to 2, and never lowers it', async (t) => {
    const { owner } = await freshDatabase(t);
    const version = async () => (await owner.query('SELECT version FROM public.schema_version')).rows[0].version;
    assert.equal(await version(), 2);
    await owner.query('UPDATE public.schema_version SET version = 5');
    await owner.query(MIGRATION);
    assert.equal(await version(), 5);
  });

  test('the undo in the header removes everything, and the migration runs again after it', async (t) => {
    const user = randomUUID();
    const { owner } = await freshDatabase(t, { accounts: { [user]: vaultFields() } });
    const undo = MIGRATION.split('TO UNDO')[1].split('BEGIN;')[0].match(/^--\s+(?:DROP|UPDATE).*$/gm);
    assert.equal(undo.length, 3);
    for (const line of undo) await owner.query(line.replace(/^--\s+/, ''));
    const left = await owner.query(`SELECT 1 FROM pg_proc WHERE proname LIKE 'account_vaults%'`);
    assert.equal(left.rowCount, 0);
    await owner.query(MIGRATION);
    assert.deepEqual((await readRow(owner, user)).data, vaultFields());
  });
});

test('verify_migration_state.sql reads MISSING before and applied after', async (t) => {
  const { owner } = await freshDatabase(t, { migrate: false });
  const statuses = async () =>
    (await owner.query(VERIFY)).rows.filter((r) => r.check_name.startsWith('account_vaults')).map((r) => r.status);
  assert.deepEqual(await statuses(), ['MISSING', 'MISSING', 'MISSING']);
  await owner.query(MIGRATION);
  assert.deepEqual(await statuses(), ['applied', 'applied', 'applied']);
  await owner.query('GRANT SELECT ON public.account_vaults TO anon');
  await owner.query('ALTER TABLE public.account_vaults DISABLE TRIGGER account_vaults_before_update');
  assert.deepEqual((await statuses()).sort(), ['MISSING', 'MISSING', 'applied']);
});
