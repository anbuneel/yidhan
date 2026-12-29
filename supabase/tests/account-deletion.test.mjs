/**
 * `add_account_deletion_workflow.sql` + `harden_account_deletion_workflow.sql`
 * against a real Postgres.
 *
 * Run with a local server:
 *
 *   TEST_DATABASE_URL=postgres://postgres:postgres@localhost:5432/postgres npm run test:db
 */

import assert from 'node:assert/strict';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { describe, test } from 'node:test';
import {
  CHECK_VIOLATION, NOT_ALLOWED, VERIFY,
  freshDatabase, refused, sql, untilBlocked,
} from './kit.mjs';

const WORKFLOW_MIGRATION = sql('migrations/add_account_deletion_workflow.sql');
const HARDEN_MIGRATION = sql('migrations/harden_account_deletion_workflow.sql');
const ACCOUNT_DELETION_VERIFY = sql('account_deletion_verification.sql');
const INVALID_STATE = '55000';

/** Minimal app tables referenced by delete_account_app_data(). */
const APP_TABLES = `
CREATE TABLE public.notes (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE
);
CREATE TABLE public.tags (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE
);
CREATE TABLE public.note_tags (
  note_id uuid NOT NULL REFERENCES public.notes(id) ON DELETE CASCADE,
  tag_id uuid NOT NULL REFERENCES public.tags(id) ON DELETE CASCADE,
  PRIMARY KEY (note_id, tag_id)
);
CREATE TABLE public.note_shares (
  id uuid PRIMARY KEY,
  note_id uuid NOT NULL REFERENCES public.notes(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE
);
`;

async function setupDeletionDb(t, { users = [], applyHarden = true } = {}) {
  const accounts = Object.fromEntries(users.map((id) => [id, {}]));
  const env = await freshDatabase(t, { migrate: false, accounts });
  await env.owner.query(APP_TABLES);
  await env.owner.query(WORKFLOW_MIGRATION);
  if (applyHarden) {
    await env.owner.query(HARDEN_MIGRATION);
  }
  return env;
}

async function seedUserAppData(owner, userId) {
  const noteId = randomUUID();
  const tagId = randomUUID();
  const shareId = randomUUID();
  await owner.query('INSERT INTO public.notes (id, user_id) VALUES ($1, $2)', [noteId, userId]);
  await owner.query('INSERT INTO public.tags (id, user_id) VALUES ($1, $2)', [tagId, userId]);
  await owner.query('INSERT INTO public.note_tags (note_id, tag_id) VALUES ($1, $2)', [noteId, tagId]);
  await owner.query(
    'INSERT INTO public.note_shares (id, note_id, user_id) VALUES ($1, $2, $3)',
    [shareId, noteId, userId]
  );
  return { noteId, tagId, shareId };
}

async function countUserAppData(owner, userId) {
  const { rows } = await owner.query(
    `SELECT
       (SELECT count(*)::int FROM public.notes WHERE user_id = $1) AS notes,
       (SELECT count(*)::int FROM public.tags WHERE user_id = $1) AS tags,
       (SELECT count(*)::int FROM public.note_shares WHERE user_id = $1) AS shares,
       (SELECT count(*)::int FROM public.note_tags nt
        JOIN public.notes n ON n.id = nt.note_id
        WHERE n.user_id = $1) AS note_tags`,
    [userId]
  );
  return {
    notes: rows[0].notes,
    tags: rows[0].tags,
    shares: rows[0].shares,
    noteTags: rows[0].note_tags,
  };
}

async function createRequestRow(owner, userId, overrides = {}) {
  const defaults = {
    requested_at: '2026-12-01T00:00:00Z',
    release_at: '2026-12-15T00:00:00Z',
    cancelled_at: null,
    status: 'pending',
    attempt_count: 0,
    last_attempt_at: null,
    next_attempt_at: null,
    processing_started_at: null,
    processing_worker_id: null,
    app_data_deleted_at: null,
    error: null,
  };
  const row = { ...defaults, ...overrides };
  const hasAppDataDeletedAt = 'app_data_deleted_at' in overrides || (
    await owner.query(
      `SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'account_deletion_requests'
         AND column_name = 'app_data_deleted_at'`
    )
  ).rowCount > 0;

  if (hasAppDataDeletedAt) {
    await owner.query(
      `INSERT INTO public.account_deletion_requests (
         user_id, requested_at, release_at, cancelled_at, status,
         attempt_count, last_attempt_at, next_attempt_at,
         processing_started_at, processing_worker_id, app_data_deleted_at, error
       ) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)`,
      [
        userId, row.requested_at, row.release_at, row.cancelled_at, row.status,
        row.attempt_count, row.last_attempt_at, row.next_attempt_at,
        row.processing_started_at, row.processing_worker_id, row.app_data_deleted_at, row.error,
      ]
    );
  } else {
    await owner.query(
      `INSERT INTO public.account_deletion_requests (
         user_id, requested_at, release_at, cancelled_at, status,
         attempt_count, last_attempt_at, next_attempt_at,
         processing_started_at, processing_worker_id, error
       ) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)`,
      [
        userId, row.requested_at, row.release_at, row.cancelled_at, row.status,
        row.attempt_count, row.last_attempt_at, row.next_attempt_at,
        row.processing_started_at, row.processing_worker_id, row.error,
      ]
    );
  }
}

async function mintConfirmationToken(service, userId) {
  const token = randomBytes(32).toString('hex');
  const tokenHash = createHash('sha256').update(token).digest('hex');
  await service.query(
    `INSERT INTO public.sensitive_action_confirmations (user_id, action, token_hash, method, expires_at)
     VALUES ($1, 'account_deletion', $2, 'password', now() + INTERVAL '10 minutes')`,
    [userId, tokenHash]
  );
  return token;
}

// ---------------------------------------------------------------------------

describe('cancellation guards (Problem 2)', () => {
  test('cancel while pending succeeds, and cancelling again or with no row returns null', async (t) => {
    const user = randomUUID();
    const other = randomUUID();
    const { owner, device } = await setupDeletionDb(t, { users: [user, other] });
    await createRequestRow(owner, user, {
      status: 'pending',
      release_at: new Date(Date.now() + 7 * 86400_000).toISOString(),
    });

    const authed = await device(user);
    const { rows } = await authed.query('SELECT * FROM public.cancel_account_deletion()');
    assert.equal(rows[0].user_id, user);
    assert.equal(rows[0].status, 'cancelled');
    assert.ok(rows[0].cancelled_at);

    // Second cancel returns a row of nulls (PostgREST NULL) without error.
    const again = await authed.query('SELECT * FROM public.cancel_account_deletion()');
    assert.equal(again.rows[0].user_id, null);

    // User with no request row also returns null without error.
    const noReq = await (await device(other)).query('SELECT * FROM public.cancel_account_deletion()');
    assert.equal(noReq.rows[0].user_id, null);
  });

  test('cancel while processing is refused with 55000 (never NULL)', async (t) => {
    const user = randomUUID();
    const { owner, as, device } = await setupDeletionDb(t, { users: [user] });
    await createRequestRow(owner, user, {
      status: 'pending',
      release_at: new Date(Date.now() - 60_000).toISOString(),
    });

    const service = await as('service_role');
    const claimed = await service.query("SELECT * FROM public.claim_due_account_deletions(10, 'w1')");
    assert.equal(claimed.rows.length, 1);
    assert.equal(claimed.rows[0].status, 'processing');

    const authed = await device(user);
    await refused(
      authed.query('SELECT * FROM public.cancel_account_deletion()'),
      INVALID_STATE,
      /already being processed/i
    );

    const row = (await owner.query(
      'SELECT status, cancelled_at FROM public.account_deletion_requests WHERE user_id = $1',
      [user]
    )).rows[0];
    assert.equal(row.status, 'processing');
    assert.equal(row.cancelled_at, null);
  });

  test('cancel after a failure with notes intact succeeds and preserves notes', async (t) => {
    const user = randomUUID();
    const { owner, as, device } = await setupDeletionDb(t, { users: [user] });
    await seedUserAppData(owner, user);
    await createRequestRow(owner, user, {
      status: 'pending',
      release_at: new Date(Date.now() - 60_000).toISOString(),
    });

    const service = await as('service_role');
    await service.query("SELECT * FROM public.claim_due_account_deletions(10, 'w1')");
    // Failure happens BEFORE delete_account_app_data() runs: app_data_deleted_at stays NULL.
    await service.query("SELECT * FROM public.mark_account_deletion_failed($1, 'transient error')", [user]);

    const authed = await device(user);
    const { rows } = await authed.query('SELECT * FROM public.cancel_account_deletion()');
    assert.equal(rows[0].status, 'cancelled');
    assert.ok(rows[0].cancelled_at);
    assert.deepEqual(await countUserAppData(owner, user), { notes: 1, tags: 1, shares: 1, noteTags: 1 });
  });

  test('cancel after a failure with notes deleted is refused with 55000, and skip/re-request are refused too', async (t) => {
    const user = randomUUID();
    const { owner, as, device } = await setupDeletionDb(t, { users: [user] });
    await seedUserAppData(owner, user);
    await createRequestRow(owner, user, {
      status: 'pending',
      release_at: new Date(Date.now() - 60_000).toISOString(),
    });

    const service = await as('service_role');
    await service.query("SELECT * FROM public.claim_due_account_deletions(10, 'w1')");
    await service.query('SELECT public.delete_account_app_data($1)', [user]);
    // Auth user deletion fails afterwards.
    await service.query("SELECT * FROM public.mark_account_deletion_failed($1, 'auth api 500')", [user]);

    const afterFail = (await owner.query(
      'SELECT status, app_data_deleted_at FROM public.account_deletion_requests WHERE user_id = $1',
      [user]
    )).rows[0];
    assert.equal(afterFail.status, 'failed');
    assert.ok(afterFail.app_data_deleted_at, 'app_data_deleted_at must survive mark_account_deletion_failed');
    assert.deepEqual(await countUserAppData(owner, user), { notes: 0, tags: 0, shares: 0, noteTags: 0 });

    // Cancel must be refused with 55000.
    const authed = await device(user);
    await refused(
      authed.query('SELECT * FROM public.cancel_account_deletion()'),
      INVALID_STATE,
      /already being processed/i
    );

    // Worker skip-cancelled must also be refused with 55000.
    await refused(
      service.query('SELECT * FROM public.mark_account_deletion_skipped_cancelled($1)', [user]),
      INVALID_STATE
    );

    // Re-requesting deletion must also be refused so it cannot reset the 14-day clock.
    const token = await mintConfirmationToken(service, user);
    await refused(
      authed.query('SELECT * FROM public.request_account_deletion($1)', [token]),
      INVALID_STATE
    );

    // Table constraint itself rejects marking a deleted-data row as cancelled.
    await refused(
      owner.query(
        "UPDATE public.account_deletion_requests SET status = 'cancelled', cancelled_at = now() WHERE user_id = $1",
        [user]
      ),
      CHECK_VIOLATION
    );
  });

  test('delete_account_app_data refuses pending, cancelled, or failed rows without deleting notes, and isolates other users', async (t) => {
    const user = randomUUID();
    const bystander = randomUUID();
    const { owner, as } = await setupDeletionDb(t, { users: [user, bystander] });
    await seedUserAppData(owner, user);
    await seedUserAppData(owner, bystander);
    const service = await as('service_role');

    // No request row at all.
    await refused(service.query('SELECT public.delete_account_app_data($1)', [user]), INVALID_STATE);
    assert.deepEqual(await countUserAppData(owner, user), { notes: 1, tags: 1, shares: 1, noteTags: 1 });

    // Pending row.
    await createRequestRow(owner, user, { status: 'pending' });
    await refused(service.query('SELECT public.delete_account_app_data($1)', [user]), INVALID_STATE);
    assert.deepEqual(await countUserAppData(owner, user), { notes: 1, tags: 1, shares: 1, noteTags: 1 });

    // Cancelled row.
    await owner.query(
      "UPDATE public.account_deletion_requests SET status = 'cancelled', cancelled_at = now() WHERE user_id = $1",
      [user]
    );
    await refused(service.query('SELECT public.delete_account_app_data($1)', [user]), INVALID_STATE);
    assert.deepEqual(await countUserAppData(owner, user), { notes: 1, tags: 1, shares: 1, noteTags: 1 });

    // Processing row succeeds and leaves bystander untouched.
    await owner.query(
      `UPDATE public.account_deletion_requests
       SET status = 'processing', cancelled_at = NULL, processing_started_at = now()
       WHERE user_id = $1`,
      [user]
    );
    await service.query('SELECT public.delete_account_app_data($1)', [user]);
    assert.deepEqual(await countUserAppData(owner, user), { notes: 0, tags: 0, shares: 0, noteTags: 0 });
    assert.deepEqual(await countUserAppData(owner, bystander), { notes: 1, tags: 1, shares: 1, noteTags: 1 });
  });

  test('race: cancel blocks behind delete_account_app_data lock and is refused with 55000', async (t) => {
    const user = randomUUID();
    const { owner, as, device } = await setupDeletionDb(t, { users: [user] });
    await seedUserAppData(owner, user);
    await createRequestRow(owner, user, {
      status: 'pending',
      release_at: new Date(Date.now() - 60_000).toISOString(),
    });

    const service = await as('service_role');
    await service.query("SELECT * FROM public.claim_due_account_deletions(10, 'w1')");

    const authed = await device(user);
    await service.query('BEGIN');
    await service.query('SELECT public.delete_account_app_data($1)', [user]);

    // Cancel starts while delete_account_app_data holds the row lock.
    const cancelPromise = authed.query('SELECT * FROM public.cancel_account_deletion()');
    const cancelOutcome = refused(cancelPromise, INVALID_STATE, /already being processed/i);
    await untilBlocked(owner);

    await service.query('COMMIT');
    await cancelOutcome;

    const row = (await owner.query(
      'SELECT status, cancelled_at, app_data_deleted_at FROM public.account_deletion_requests WHERE user_id = $1',
      [user]
    )).rows[0];
    assert.equal(row.status, 'processing');
    assert.equal(row.cancelled_at, null);
    assert.ok(row.app_data_deleted_at);
    assert.deepEqual(await countUserAppData(owner, user), { notes: 0, tags: 0, shares: 0, noteTags: 0 });
  });

  test('race: delete_account_app_data blocks behind an in-flight cancel and leaves notes intact', async (t) => {
    const user = randomUUID();
    const { owner, as, device } = await setupDeletionDb(t, { users: [user] });
    await seedUserAppData(owner, user);
    // Failed before app data was deleted -> user is still allowed to cancel.
    await createRequestRow(owner, user, {
      status: 'failed',
      attempt_count: 1,
      release_at: new Date(Date.now() - 60_000).toISOString(),
      app_data_deleted_at: null,
    });

    const authed = await device(user);
    const service = await as('service_role');

    await authed.query('BEGIN');
    const cancelRes = await authed.query('SELECT * FROM public.cancel_account_deletion()');
    assert.equal(cancelRes.rows[0].status, 'cancelled');

    // Service tries to delete app data while cancel holds the row lock.
    const deletePromise = service.query('SELECT public.delete_account_app_data($1)', [user]);
    const deleteOutcome = refused(deletePromise, INVALID_STATE);
    await untilBlocked(owner);

    await authed.query('COMMIT');
    await deleteOutcome;

    assert.deepEqual(await countUserAppData(owner, user), { notes: 1, tags: 1, shares: 1, noteTags: 1 });
    const row = (await owner.query(
      'SELECT status, cancelled_at, app_data_deleted_at FROM public.account_deletion_requests WHERE user_id = $1',
      [user]
    )).rows[0];
    assert.equal(row.status, 'cancelled');
    assert.ok(row.cancelled_at);
    assert.equal(row.app_data_deleted_at, null);
  });
});

describe('retries and stale reclaim past 10 attempts (Problem 1)', () => {
  test('an 11th attempt is claimed, and backoff switches to daily pace at attempt 10+', async (t) => {
    const user = randomUUID();
    const { owner, as } = await setupDeletionDb(t, { users: [user] });
    await createRequestRow(owner, user, {
      status: 'failed',
      attempt_count: 10,
      release_at: new Date(Date.now() - 5 * 86400_000).toISOString(),
      next_attempt_at: new Date(Date.now() - 60_000).toISOString(),
    });

    const service = await as('service_role');
    const claimed = await service.query("SELECT * FROM public.claim_due_account_deletions(10, 'w11')");
    assert.equal(claimed.rows.length, 1);
    assert.equal(claimed.rows[0].user_id, user);
    assert.equal(claimed.rows[0].attempt_count, 11);
    assert.equal(claimed.rows[0].status, 'processing');

    const failed = await service.query(
      "SELECT *, EXTRACT(EPOCH FROM (next_attempt_at - now())) / 3600.0 AS wait_hours FROM public.mark_account_deletion_failed($1, 'still failing')",
      [user]
    );
    const waitHours = Number(failed.rows[0].wait_hours);
    assert.ok(waitHours >= 22.9 && waitHours <= 23.1, `expected ~23h backoff, got ${waitHours}h`);

    // Not claimable immediately because next_attempt_at is ~23h in the future.
    const nextClaim = await service.query("SELECT * FROM public.claim_due_account_deletions(10, 'w12')");
    assert.equal(nextClaim.rows.length, 0);
  });

  test('a stale processing row is reclaimed, including at attempt_count >= 10, while a fresh one is not', async (t) => {
    const staleUser = randomUUID();
    const freshUser = randomUUID();
    const { owner, as } = await setupDeletionDb(t, { users: [staleUser, freshUser] });

    await createRequestRow(owner, staleUser, {
      status: 'processing',
      attempt_count: 10,
      release_at: new Date(Date.now() - 3 * 86400_000).toISOString(),
      processing_started_at: new Date(Date.now() - 2 * 3600_000).toISOString(),
      processing_worker_id: 'crashed-worker',
    });
    await createRequestRow(owner, freshUser, {
      status: 'processing',
      attempt_count: 10,
      release_at: new Date(Date.now() - 3 * 86400_000).toISOString(),
      processing_started_at: new Date(Date.now() - 10 * 60_000).toISOString(),
      processing_worker_id: 'active-worker',
    });

    const service = await as('service_role');
    const claimed = await service.query("SELECT * FROM public.claim_due_account_deletions(10, 'reclaim-worker')");
    assert.equal(claimed.rows.length, 1);
    assert.equal(claimed.rows[0].user_id, staleUser);
    assert.equal(claimed.rows[0].attempt_count, 11);
    assert.equal(claimed.rows[0].processing_worker_id, 'reclaim-worker');
  });

  test('get_account_deletion_health returns aggregate counts only and excludes cancelled or non-overdue rows', async (t) => {
    const overdueFailed = randomUUID();
    const staleProcessing = randomUUID();
    const recentPending = randomUUID();
    const cancelledOld = randomUUID();
    const { owner, as } = await setupDeletionDb(t, {
      users: [overdueFailed, staleProcessing, recentPending, cancelledOld],
    });

    await createRequestRow(owner, overdueFailed, {
      status: 'failed',
      attempt_count: 12,
      release_at: new Date(Date.now() - 75 * 3600_000).toISOString(),
    });
    await createRequestRow(owner, staleProcessing, {
      status: 'processing',
      attempt_count: 4,
      release_at: new Date(Date.now() - 50 * 3600_000).toISOString(),
      processing_started_at: new Date(Date.now() - 2 * 3600_000).toISOString(),
    });
    // Due 12h ago (under the 48h overdue threshold): should not alert.
    await createRequestRow(owner, recentPending, {
      status: 'pending',
      attempt_count: 0,
      release_at: new Date(Date.now() - 12 * 3600_000).toISOString(),
    });
    // Cancelled long ago: must not be counted.
    await createRequestRow(owner, cancelledOld, {
      status: 'cancelled',
      cancelled_at: new Date(Date.now() - 60 * 3600_000).toISOString(),
      attempt_count: 5,
      release_at: new Date(Date.now() - 100 * 3600_000).toISOString(),
    });

    const service = await as('service_role');
    const res = await service.query('SELECT * FROM public.get_account_deletion_health()');
    assert.equal(res.rows.length, 1);
    const health = res.rows[0];
    assert.deepEqual(Object.keys(health).sort(), [
      'max_attempt_count',
      'oldest_overdue_hours',
      'overdue_count',
      'repeated_failure_count',
      'stale_processing_count',
    ]);
    assert.equal(Number(health.overdue_count), 2);
    assert.equal(Number(health.repeated_failure_count), 2);
    assert.equal(Number(health.stale_processing_count), 1);
    assert.ok(health.oldest_overdue_hours >= 74 && health.oldest_overdue_hours <= 76);
    assert.equal(health.max_attempt_count, 12);
  });

  test('10 older persistently failing requests do not starve a newer due request across daily runs', async (t) => {
    const olderUsers = Array.from({ length: 10 }, () => randomUUID());
    const newerUser = randomUUID();
    const { owner, as } = await setupDeletionDb(t, { users: [...olderUsers, newerUser] });

    // 10 older due requests (15..6 days overdue) that have already failed 10 times (23h backoff).
    for (let i = 0; i < olderUsers.length; i += 1) {
      const daysOverdue = 15 - i;
      await createRequestRow(owner, olderUsers[i], {
        status: 'failed',
        attempt_count: 10,
        requested_at: new Date(Date.now() - (daysOverdue + 14) * 86400_000).toISOString(),
        release_at: new Date(Date.now() - daysOverdue * 86400_000).toISOString(),
        last_attempt_at: new Date(Date.now() - 25 * 3600_000).toISOString(),
        next_attempt_at: new Date(Date.now() - 2 * 3600_000).toISOString(),
      });
    }

    // 1 newer due request (due 1 hour ago, never attempted yet).
    await createRequestRow(owner, newerUser, {
      status: 'pending',
      attempt_count: 0,
      requested_at: new Date(Date.now() - 15 * 86400_000).toISOString(),
      release_at: new Date(Date.now() - 3600_000).toISOString(),
    });

    const service = await as('service_role');
    let newerClaimCount = 0;

    // Simulate 3 daily batches of size 10 where every claimed request fails and waits 23h,
    // then 24h elapses before the next daily run (making all 10 older requests due again).
    for (let day = 1; day <= 3; day += 1) {
      const claimed = await service.query(
        'SELECT * FROM public.claim_due_account_deletions(10, $1)',
        [`day-${day}`]
      );
      assert.equal(claimed.rows.length, 10);

      for (const row of claimed.rows) {
        if (row.user_id === newerUser) {
          newerClaimCount += 1;
        }
        await service.query(
          "SELECT * FROM public.mark_account_deletion_failed($1, 'persistent failure')",
          [row.user_id]
        );
      }

      // Advance simulated clock by 24h so every failed row's 23h backoff expires before next day.
      await owner.query(`
        UPDATE public.account_deletion_requests
        SET last_attempt_at = last_attempt_at - INTERVAL '24 hours',
            next_attempt_at = next_attempt_at - INTERVAL '24 hours'
      `);
    }

    // With ORDER BY last_attempt_at ASC NULLS FIRST, release_at ASC:
    // - Day 1 claims newerUser first (NULLS FIRST) + 9 older ones;
    // - Day 2 claims the remaining older one first + 9 others;
    // - Across 3 daily runs, newerUser is claimed multiple times and never starved.
    assert.ok(
      newerClaimCount >= 2,
      `expected newer due request to be claimed across daily runs, got ${newerClaimCount} claims`
    );
  });
});

describe('migration idempotency, existing rows, permissions, and verification SQL', () => {
  test('migration handles pre-existing rows conservatively and runs twice safely without touching new intact failures', async (t) => {
    const pendingUser = randomUUID();
    const oldFailedUser = randomUUID();
    const oldStaleUser = randomUUID();
    const newIntactFailedUser = randomUUID();
    const { owner, as, device } = await setupDeletionDb(t, {
      users: [pendingUser, oldFailedUser, oldStaleUser, newIntactFailedUser],
      applyHarden: false,
    });

    // Seed pre-migration rows (before app_data_deleted_at exists).
    await createRequestRow(owner, pendingUser, {
      status: 'pending',
      attempt_count: 0,
      release_at: new Date(Date.now() + 7 * 86400_000).toISOString(),
    });
    await createRequestRow(owner, oldFailedUser, {
      status: 'failed',
      attempt_count: 10,
      last_attempt_at: new Date(Date.now() - 3 * 3600_000).toISOString(),
      release_at: new Date(Date.now() - 5 * 86400_000).toISOString(),
      next_attempt_at: new Date(Date.now() - 60_000).toISOString(),
    });
    await createRequestRow(owner, oldStaleUser, {
      status: 'processing',
      attempt_count: 10,
      processing_started_at: new Date(Date.now() - 2 * 3600_000).toISOString(),
      release_at: new Date(Date.now() - 5 * 86400_000).toISOString(),
    });

    // Verify verify_migration_state.sql reports MISSING before applying harden migration.
    const beforeVerify = (await owner.query(VERIFY)).rows;
    assert.equal(
      beforeVerify.find((r) => r.check_name === 'account_deletion_requests app_data_deleted_at column and guard')?.status,
      'MISSING'
    );
    assert.equal(
      beforeVerify.find((r) => r.check_name === 'get_account_deletion_health RPC (service_role only)')?.status,
      'MISSING'
    );

    // Apply migration once.
    await owner.query(HARDEN_MIGRATION);

    // Old failed & processing rows are fail-closed (app_data_deleted_at stamped) and refuse cancel.
    await refused(
      (await device(oldFailedUser)).query('SELECT * FROM public.cancel_account_deletion()'),
      INVALID_STATE
    );
    await refused(
      (await device(oldStaleUser)).query('SELECT * FROM public.cancel_account_deletion()'),
      INVALID_STATE
    );
    // Pending row can still cancel.
    const pendingCancel = await (await device(pendingUser)).query('SELECT * FROM public.cancel_account_deletion()');
    assert.equal(pendingCancel.rows[0].status, 'cancelled');

    // Both old 10-attempt rows can now be claimed for attempt 11.
    const service = await as('service_role');
    const claimed = await service.query("SELECT * FROM public.claim_due_account_deletions(10, 'post-mig')");
    assert.deepEqual(
      claimed.rows.map((r) => r.user_id).sort(),
      [oldFailedUser, oldStaleUser].sort()
    );
    for (const row of claimed.rows) {
      assert.equal(row.attempt_count, 11);
      assert.ok(row.app_data_deleted_at);
    }

    // Now create a NEW failed row whose notes are intact (app_data_deleted_at IS NULL).
    await createRequestRow(owner, newIntactFailedUser, {
      status: 'failed',
      attempt_count: 1,
      app_data_deleted_at: null,
      release_at: new Date(Date.now() - 60_000).toISOString(),
    });

    // Re-run migration a second time: must succeed AND must NOT stamp newIntactFailedUser.
    await owner.query(HARDEN_MIGRATION);

    const newRow = (await owner.query(
      'SELECT app_data_deleted_at FROM public.account_deletion_requests WHERE user_id = $1',
      [newIntactFailedUser]
    )).rows[0];
    assert.equal(newRow.app_data_deleted_at, null);
    const cancelIntact = await (await device(newIntactFailedUser)).query('SELECT * FROM public.cancel_account_deletion()');
    assert.equal(cancelIntact.rows[0].status, 'cancelled');

    // Both verification scripts pass cleanly.
    const afterVerify = (await owner.query(VERIFY)).rows;
    assert.equal(
      afterVerify.find((r) => r.check_name === 'account_deletion_requests app_data_deleted_at column and guard')?.status,
      'applied'
    );
    assert.equal(
      afterVerify.find((r) => r.check_name === 'get_account_deletion_health RPC (service_role only)')?.status,
      'applied'
    );

    const checkResult = await owner.query(ACCOUNT_DELETION_VERIFY);
    const lastResult = Array.isArray(checkResult) ? checkResult.at(-1) : checkResult;
    assert.equal(lastResult.rows[0].result, 'account_deletion_verification_passed');
  });

  test('signed-in users and anon cannot call any worker-only function', async (t) => {
    const user = randomUUID();
    const { as, device } = await setupDeletionDb(t, { users: [user] });
    const authed = await device(user);
    const anon = await as('anon');

    const workerCalls = [
      "SELECT * FROM public.claim_due_account_deletions(10, 'x')",
      `SELECT public.delete_account_app_data('${user}')`,
      `SELECT * FROM public.mark_account_deletion_failed('${user}', 'err')`,
      `SELECT * FROM public.mark_account_deletion_skipped_cancelled('${user}')`,
      'SELECT * FROM public.get_account_deletion_health()',
    ];

    for (const client of [authed, anon]) {
      for (const query of workerCalls) {
        await refused(client.query(query), NOT_ALLOWED);
      }
    }

    // Anon also cannot call user-facing RPCs.
    await refused(
      anon.query("SELECT * FROM public.request_account_deletion('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')"),
      NOT_ALLOWED
    );
    await refused(anon.query('SELECT * FROM public.cancel_account_deletion()'), NOT_ALLOWED);
  });

  test('compatible with the previously deployed worker RPC sequence', async (t) => {
    const user = randomUUID();
    const { owner, as, device } = await setupDeletionDb(t, { users: [user] });
    await seedUserAppData(owner, user);
    await createRequestRow(owner, user, {
      status: 'pending',
      release_at: new Date(Date.now() - 60_000).toISOString(),
    });

    const service = await as('service_role');
    // Exact RPC sequence of the live worker before deploying the updated Edge Function:
    const claimed = await service.query("SELECT * FROM public.claim_due_account_deletions(10, 'old-worker')");
    assert.equal(claimed.rows.length, 1);
    const before = await service.query('SELECT * FROM public.account_deletion_requests WHERE user_id = $1', [user]);
    assert.equal(before.rows[0].cancelled_at, null);
    await service.query('SELECT public.delete_account_app_data($1)', [user]);
    const after = await service.query('SELECT * FROM public.account_deletion_requests WHERE user_id = $1', [user]);
    assert.equal(after.rows[0].cancelled_at, null);
    assert.ok(after.rows[0].app_data_deleted_at);
    // Simulate auth delete failing in old worker -> mark_account_deletion_failed:
    await service.query("SELECT * FROM public.mark_account_deletion_failed($1, 'auth failed')", [user]);
    // Even with the old worker, late cancel is now refused by the new SQL.
    await refused(
      (await device(user)).query('SELECT * FROM public.cancel_account_deletion()'),
      INVALID_STATE
    );
  });
});
