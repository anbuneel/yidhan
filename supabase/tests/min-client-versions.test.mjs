/**
 * `add_min_client_versions.sql` against a real Postgres (P2, part 1).
 *
 * Run with a local server:
 *
 *   TEST_DATABASE_URL=postgres://postgres:postgres@localhost:5432/postgres npm run test:db
 */

import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { describe, test } from 'node:test';
import {
  CHECK_VIOLATION, NOT_ALLOWED, VERIFY,
  freshDatabase, refused, sql,
} from './kit.mjs';

const MIN_VERSIONS_MIGRATION = sql('migrations/add_min_client_versions.sql');
const NOT_NULL_VIOLATION = '23502';

const readFloors = async (client) =>
  (await client.query(
    'SELECT version, min_web_version, min_ios_version, min_android_version FROM public.schema_version'
  )).rows;

describe('add_min_client_versions.sql', () => {
  test('adds all three columns defaulting to 1 and leaves schema_version.version at 2', async (t) => {
    const { owner } = await freshDatabase(t);
    await owner.query(MIN_VERSIONS_MIGRATION);
    assert.deepEqual(await readFloors(owner), [{
      version: 2,
      min_web_version: 1,
      min_ios_version: 1,
      min_android_version: 1,
    }]);
  });

  test('is idempotent and keeps raised floor values on re-run', async (t) => {
    const { owner } = await freshDatabase(t);
    await owner.query(MIN_VERSIONS_MIGRATION);
    await owner.query(
      'UPDATE public.schema_version SET min_web_version = 3, min_ios_version = 4, min_android_version = 5 WHERE id'
    );
    await owner.query(MIN_VERSIONS_MIGRATION);
    assert.deepEqual(await readFloors(owner), [{
      version: 2,
      min_web_version: 3,
      min_ios_version: 4,
      min_android_version: 5,
    }]);
  });

  test('sql_editor can raise and lower each floor independently, and invalid values are refused', async (t) => {
    const { owner } = await freshDatabase(t);
    await owner.query(MIN_VERSIONS_MIGRATION);

    await owner.query('UPDATE public.schema_version SET min_ios_version = 7 WHERE id');
    assert.deepEqual(await readFloors(owner), [{
      version: 2,
      min_web_version: 1,
      min_ios_version: 7,
      min_android_version: 1,
    }]);

    // Lowering a floor back down (e.g. after a regression) must succeed.
    await owner.query('UPDATE public.schema_version SET min_ios_version = 2 WHERE id');
    assert.equal((await readFloors(owner))[0].min_ios_version, 2);

    for (const column of ['min_web_version', 'min_ios_version', 'min_android_version']) {
      await refused(
        owner.query(`UPDATE public.schema_version SET ${column} = 0 WHERE id`),
        CHECK_VIOLATION
      );
      await refused(
        owner.query(`UPDATE public.schema_version SET ${column} = -3 WHERE id`),
        CHECK_VIOLATION
      );
      await refused(
        owner.query(`UPDATE public.schema_version SET ${column} = NULL WHERE id`),
        NOT_NULL_VIOLATION
      );
    }
  });

  test('authenticated can read the floors but cannot write or delete them; anon reads nothing', async (t) => {
    const user = randomUUID();
    const { owner, as, device } = await freshDatabase(t);
    await owner.query(MIN_VERSIONS_MIGRATION);
    await owner.query('UPDATE public.schema_version SET min_android_version = 3 WHERE id');

    const authed = await device(user);
    assert.deepEqual(await readFloors(authed), [{
      version: 2,
      min_web_version: 1,
      min_ios_version: 1,
      min_android_version: 3,
    }]);

    // Blocked actions for authenticated: INSERT refused by RLS; UPDATE and DELETE touch 0 rows.
    await refused(
      authed.query('INSERT INTO public.schema_version (id, version, min_web_version) VALUES (false, 2, 1)'),
      NOT_ALLOWED
    );
    const updateRes = await authed.query('UPDATE public.schema_version SET min_web_version = 99 WHERE id');
    assert.equal(updateRes.rowCount, 0);
    const deleteRes = await authed.query('DELETE FROM public.schema_version WHERE id');
    assert.equal(deleteRes.rowCount, 0);
    assert.deepEqual(await readFloors(owner), [{
      version: 2,
      min_web_version: 1,
      min_ios_version: 1,
      min_android_version: 3,
    }]);

    // Blocked actions for anon: SELECT returns no rows, writes refused or 0 rows.
    const anon = await as('anon');
    assert.deepEqual(await readFloors(anon), []);
    await refused(
      anon.query('INSERT INTO public.schema_version (id, version, min_web_version) VALUES (false, 2, 1)'),
      NOT_ALLOWED
    );
    assert.equal((await anon.query('UPDATE public.schema_version SET min_web_version = 99 WHERE id')).rowCount, 0);
  });

  test('the undo in the header drops the columns cleanly and the migration runs again after it', async (t) => {
    const { owner } = await freshDatabase(t);
    await owner.query(MIN_VERSIONS_MIGRATION);

    const undo = MIN_VERSIONS_MIGRATION.split('TO UNDO:')[1].split('BEGIN;')[0].match(/^--\s+ALTER.*$/gm);
    assert.equal(undo?.length, 1);
    await owner.query(undo[0].replace(/^--\s+/, ''));

    // Existing `version` column and row survive untouched.
    const row = (await owner.query('SELECT version FROM public.schema_version')).rows;
    assert.deepEqual(row, [{ version: 2 }]);

    // Selecting a dropped column raises 42703 (undefined_column).
    await refused(
      owner.query('SELECT min_web_version FROM public.schema_version'),
      '42703'
    );

    // Re-applying restores all three columns at default 1.
    await owner.query(MIN_VERSIONS_MIGRATION);
    assert.deepEqual(await readFloors(owner), [{
      version: 2,
      min_web_version: 1,
      min_ios_version: 1,
      min_android_version: 1,
    }]);
  });

  test('verify_migration_state.sql reads MISSING before, applied after, and MISSING if a constraint is dropped', async (t) => {
    const { owner } = await freshDatabase(t);
    const status = async () =>
      (await owner.query(VERIFY)).rows.find((r) => r.check_name === 'schema_version min client version columns')?.status;

    assert.equal(await status(), 'MISSING');
    await owner.query(MIN_VERSIONS_MIGRATION);
    assert.equal(await status(), 'applied');

    await owner.query('ALTER TABLE public.schema_version DROP CONSTRAINT chk_schema_version_min_ios');
    assert.equal(await status(), 'MISSING');
  });
});
