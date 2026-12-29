# Account deletion hardening — temporary rollout todo

Temporary checklist for rolling out PR #501 (`fix_account_deletion_workflow`).
**Delete this file once every box below is checked.**

Everything runs in order. Do not skip step 2. The new SQL works with the current
live worker, so applying the migration before deploying the worker is safe.

---

## 1. Apply the migration

- [ ] Open the live Supabase project -> **SQL Editor**.
- [ ] Run [`supabase/migrations/harden_account_deletion_workflow.sql`](../../supabase/migrations/harden_account_deletion_workflow.sql).
- [ ] Confirm it finishes with `COMMIT` and no errors.

## 2. Verify the database

- [ ] Run [`supabase/account_deletion_verification.sql`](../../supabase/account_deletion_verification.sql) in the SQL Editor.
  - Expected output: `account_deletion_verification_passed`.
- [ ] Run [`supabase/migrations/verify_migration_state.sql`](../../supabase/migrations/verify_migration_state.sql) in the SQL Editor.
  - Confirm these two new rows read `applied` (and no other row reads `MISSING`):
    - `account_deletion_requests app_data_deleted_at column and guard`
    - `get_account_deletion_health RPC (service_role only)`
- [ ] Paste the `verify_migration_state.sql` output into PR #501 (per `docs/setup/release-checklist.md`).

## 3. Set Edge Function secrets

- [ ] Set `SENTRY_DSN` for `process-account-deletions` (in Supabase Dashboard -> **Edge Functions -> Secrets**, or via CLI):

  ```bash
  supabase secrets set SENTRY_DSN="<your-sentry-dsn>"
  ```

- [ ] Optional — only if you want non-default values:
  - `SENTRY_ENVIRONMENT` (default: `production`)
  - `SENTRY_CRON_MONITOR_SLUG` (default: `process-account-deletions`)
  - `SENTRY_CRON_SCHEDULE` (default: `30 3 * * *`)

## 4. Deploy the updated worker

- [ ] Deploy `process-account-deletions` (includes `index.ts`, `worker.ts`, and `sentry.ts`):

  ```bash
  supabase functions deploy process-account-deletions
  ```

## 5. Check the schedule and Sentry Cron Monitor

- [ ] Confirm the `pg_cron` job is active in the SQL Editor:

  ```sql
  SELECT jobid, jobname, schedule, active
  FROM cron.job
  WHERE jobname = 'process-account-deletions';
  ```

- [ ] Run the normal smoke test from [`supabase/account_deletion_schedule.sql`](../../supabase/account_deletion_schedule.sql) (`body := jsonb_build_object('source', 'manual_pg_net_smoke')`) and inspect `net._http_response` for HTTP `200`.
- [ ] Open **Sentry -> Crons** and confirm:
  - Monitor `process-account-deletions` (`30 3 * * *` UTC) was created with an `ok` check-in.
  - An alert rule is enabled to notify you on **missed** and **failed** check-ins.

## 6. Confirm a test alert arrives

- [ ] Run a safe test alert from the Supabase SQL Editor (touches no user rows):

  ```sql
  SELECT net.http_post(
    url := (
      SELECT decrypted_secret
      FROM vault.decrypted_secrets
      WHERE name = 'account_deletion_function_url'
    ),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer ' || (
        SELECT decrypted_secret
        FROM vault.decrypted_secrets
        WHERE name = 'account_deletion_function_bearer'
      ),
      'x-account-deletion-secret', (
        SELECT decrypted_secret
        FROM vault.decrypted_secrets
        WHERE name = 'account_deletion_worker_secret'
      )
    ),
    body := jsonb_build_object('testAlert', true),
    timeout_milliseconds := 10000
  ) AS request_id;
  ```

- [ ] Check the response (replace `<request_id>`):

  ```sql
  SELECT id, status_code, content, error_msg, created
  FROM net._http_response
  WHERE id = <request_id>;
  ```

  - Expected: `status_code = 200` and `"alertSent": true` in `content`.
- [ ] Open **Sentry -> Issues** and confirm `Account deletion worker alert: account_deletion_test_alert` arrived with only `{"test_alert": 1}` in `extra` and no user data.

## 7. Merge & clean up

- [ ] Confirm CI checks (`CI`, `iOS`, `Android`, `database`) are green on PR #501 and merge it.
- [ ] Delete this file (`docs/setup/account-deletion-rollout-todo.md`).

---

## Rollback (only if needed)

1. Redeploy the previous `process-account-deletions` function first (and optionally unset `SENTRY_DSN`). It stays compatible with the new SQL.
2. Only undo the SQL if `SELECT count(*) FROM public.account_deletion_requests WHERE app_data_deleted_at IS NOT NULL;` is `0`: re-apply functions from `supabase/migrations/add_account_deletion_workflow.sql`, then drop `get_account_deletion_health()`, constraint `account_deletion_requests_no_cancel_after_delete_check`, and column `app_data_deleted_at`.
3. Revert the PR commit on `main`.
