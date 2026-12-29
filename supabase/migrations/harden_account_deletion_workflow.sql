-- Harden account deletion workflow:
-- 1. Never abandon due deletions after 10 attempts; retry daily (23h backoff)
--    after attempt 10 and reclaim stale processing rows at any attempt count.
-- 2. Refuse cancel_account_deletion() once processing starts or once app data
--    has been deleted (recorded in the same transaction as the delete via
--    app_data_deleted_at). Raise ERRCODE 55000 instead of returning NULL.
-- 3. Lock and verify processing state inside delete_account_app_data() before
--    deleting any rows, and guard mark_account_deletion_skipped_cancelled()
--    and request_account_deletion() against reverting an irreversible delete.
-- 4. Add service_role-only get_account_deletion_health() returning aggregate
--    counts only (no user IDs, emails, or raw error text) for worker alerting.
--
-- Safe to run twice. Compatible with the previously deployed worker because all
-- existing function signatures and return types are preserved.
--
-- Pre-existing rows:
-- When app_data_deleted_at is first added, rows already in status 'failed' or
-- 'processing' with attempt_count > 0 have no record of whether their notes
-- were deleted before this migration. We treat them conservatively (fail closed)
-- by stamping app_data_deleted_at so a late cancel cannot restore an empty
-- account. Because this backfill runs only when the column is added, re-running
-- the migration later leaves newly failed rows whose notes are intact untouched.
--
-- TO UNDO (only before deploying the updated worker, and only if no in-flight
-- deletion relies on app_data_deleted_at):
--   Re-apply the function definitions from add_account_deletion_workflow.sql,
--   DROP FUNCTION IF EXISTS public.get_account_deletion_health();
--   ALTER TABLE public.account_deletion_requests
--     DROP CONSTRAINT IF EXISTS account_deletion_requests_no_cancel_after_delete_check,
--     DROP COLUMN IF EXISTS app_data_deleted_at;

BEGIN;

DO $$
BEGIN
  IF to_regclass('public.account_deletion_requests') IS NULL THEN
    RAISE EXCEPTION 'account_deletion_requests table not found. Apply add_account_deletion_workflow.sql first.';
  END IF;
END;
$$;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'account_deletion_requests'
      AND column_name = 'app_data_deleted_at'
  ) THEN
    ALTER TABLE public.account_deletion_requests
      ADD COLUMN app_data_deleted_at timestamptz;

    -- Fail closed for pre-existing failed/processing rows that already attempted
    -- deletion before this migration: we cannot know whether their notes were
    -- already deleted.
    UPDATE public.account_deletion_requests
    SET app_data_deleted_at = COALESCE(last_attempt_at, processing_started_at, updated_at, now())
    WHERE status IN ('failed', 'processing')
      AND cancelled_at IS NULL
      AND attempt_count > 0;
  END IF;
END;
$$;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE connamespace = 'public'::regnamespace
      AND conrelid = 'public.account_deletion_requests'::regclass
      AND conname = 'account_deletion_requests_no_cancel_after_delete_check'
  ) THEN
    ALTER TABLE public.account_deletion_requests
      ADD CONSTRAINT account_deletion_requests_no_cancel_after_delete_check
      CHECK (
        app_data_deleted_at IS NULL
        OR (status <> 'cancelled' AND cancelled_at IS NULL)
      );
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.request_account_deletion(confirmation_token text)
RETURNS public.account_deletion_requests
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  calling_user_id uuid := auth.uid();
  confirmation_id uuid;
  request_row public.account_deletion_requests;
  hashed_token text;
BEGIN
  IF calling_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required to request account deletion.'
      USING ERRCODE = '42501';
  END IF;

  IF confirmation_token IS NULL OR length(confirmation_token) < 32 THEN
    RAISE EXCEPTION 'Fresh confirmation is required to request account deletion.'
      USING ERRCODE = '42501';
  END IF;

  hashed_token := encode(extensions.digest(confirmation_token, 'sha256'), 'hex');

  SELECT id INTO confirmation_id
  FROM public.sensitive_action_confirmations
  WHERE user_id = calling_user_id
    AND action = 'account_deletion'
    AND token_hash = hashed_token
    AND consumed_at IS NULL
    AND expires_at > now()
  FOR UPDATE;

  IF confirmation_id IS NULL THEN
    RAISE EXCEPTION 'Fresh confirmation is required to request account deletion.'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.sensitive_action_confirmations
  SET consumed_at = now()
  WHERE id = confirmation_id;

  INSERT INTO public.account_deletion_requests (
    user_id,
    requested_at,
    release_at,
    cancelled_at,
    status,
    attempt_count,
    last_attempt_at,
    next_attempt_at,
    processing_started_at,
    processing_worker_id,
    app_data_deleted_at,
    released_at,
    error
  )
  VALUES (
    calling_user_id,
    now(),
    now() + INTERVAL '14 days',
    NULL,
    'pending',
    0,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL
  )
  ON CONFLICT (user_id) DO UPDATE
  SET requested_at = EXCLUDED.requested_at,
      release_at = EXCLUDED.release_at,
      cancelled_at = NULL,
      status = 'pending',
      attempt_count = 0,
      last_attempt_at = NULL,
      next_attempt_at = NULL,
      processing_started_at = NULL,
      processing_worker_id = NULL,
      app_data_deleted_at = NULL,
      released_at = NULL,
      error = NULL
  WHERE public.account_deletion_requests.status <> 'processing'
    AND public.account_deletion_requests.app_data_deleted_at IS NULL
  RETURNING * INTO request_row;

  IF request_row.user_id IS NULL THEN
    RAISE EXCEPTION 'Account deletion is already being processed.'
      USING ERRCODE = '55000';
  END IF;

  RETURN request_row;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_account_deletion()
RETURNS public.account_deletion_requests
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  calling_user_id uuid := auth.uid();
  request_row public.account_deletion_requests;
BEGIN
  IF calling_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required to cancel account deletion.'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO request_row
  FROM public.account_deletion_requests
  WHERE user_id = calling_user_id
  FOR UPDATE;

  IF NOT FOUND OR request_row.status = 'cancelled' THEN
    RETURN NULL;
  END IF;

  IF request_row.status IN ('processing', 'released')
     OR request_row.app_data_deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Account deletion is already being processed.'
      USING ERRCODE = '55000';
  END IF;

  UPDATE public.account_deletion_requests
  SET cancelled_at = now(),
      status = 'cancelled',
      processing_started_at = NULL,
      processing_worker_id = NULL,
      next_attempt_at = NULL,
      error = NULL
  WHERE user_id = calling_user_id
    AND status IN ('pending', 'failed')
    AND app_data_deleted_at IS NULL
  RETURNING * INTO request_row;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Account deletion is already being processed.'
      USING ERRCODE = '55000';
  END IF;

  RETURN request_row;
END;
$$;

CREATE OR REPLACE FUNCTION public.claim_due_account_deletions(
  batch_limit integer DEFAULT 10,
  worker_id text DEFAULT NULL
)
RETURNS SETOF public.account_deletion_requests
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  effective_limit integer := LEAST(GREATEST(COALESCE(batch_limit, 10), 1), 50);
BEGIN
  IF auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'Only service_role may claim account deletions.'
      USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  WITH due AS (
    SELECT user_id
    FROM public.account_deletion_requests
    WHERE cancelled_at IS NULL
      AND release_at <= now()
      AND (
        status IN ('pending', 'failed')
        OR (
          status = 'processing'
          AND (
            processing_started_at IS NULL
            OR processing_started_at < now() - INTERVAL '1 hour'
          )
        )
      )
      AND (next_attempt_at IS NULL OR next_attempt_at <= now())
    ORDER BY last_attempt_at ASC NULLS FIRST, release_at ASC
    LIMIT effective_limit
    FOR UPDATE SKIP LOCKED
  )
  UPDATE public.account_deletion_requests adr
  SET status = 'processing',
      processing_started_at = now(),
      processing_worker_id = COALESCE(worker_id, extensions.gen_random_uuid()::text),
      attempt_count = adr.attempt_count + 1,
      last_attempt_at = now(),
      next_attempt_at = NULL,
      error = NULL
  FROM due
  WHERE adr.user_id = due.user_id
  RETURNING adr.*;
END;
$$;

CREATE OR REPLACE FUNCTION public.delete_account_app_data(target_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  request_row public.account_deletion_requests;
BEGIN
  IF auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'Only service_role may delete account app data.'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO request_row
  FROM public.account_deletion_requests
  WHERE user_id = target_user_id
  FOR UPDATE;

  IF NOT FOUND
     OR request_row.status <> 'processing'
     OR request_row.cancelled_at IS NOT NULL THEN
    RAISE EXCEPTION 'Account deletion request is not in processing state.'
      USING ERRCODE = '55000';
  END IF;

  DELETE FROM public.note_shares
  WHERE user_id = target_user_id;

  DELETE FROM public.note_tags nt
  WHERE EXISTS (
    SELECT 1 FROM public.notes n
    WHERE n.id = nt.note_id
      AND n.user_id = target_user_id
  )
  OR EXISTS (
    SELECT 1 FROM public.tags t
    WHERE t.id = nt.tag_id
      AND t.user_id = target_user_id
  );

  DELETE FROM public.notes
  WHERE user_id = target_user_id;

  DELETE FROM public.tags
  WHERE user_id = target_user_id;

  UPDATE public.account_deletion_requests
  SET app_data_deleted_at = COALESCE(app_data_deleted_at, now())
  WHERE user_id = target_user_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.mark_account_deletion_failed(
  target_user_id uuid,
  failure_detail text
)
RETURNS public.account_deletion_requests
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  request_row public.account_deletion_requests;
BEGIN
  IF auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'Only service_role may mark account deletion failures.'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.account_deletion_requests
  SET status = 'failed',
      error = left(COALESCE(failure_detail, 'Unknown failure'), 1000),
      processing_started_at = NULL,
      processing_worker_id = NULL,
      -- Attempts 1..9 back off from 15m up to 2h. From attempt 10 onward,
      -- retry on a daily cadence (23h avoids drifting past a daily cron by seconds).
      next_attempt_at = CASE
        WHEN attempt_count >= 10 THEN now() + INTERVAL '23 hours'
        ELSE now() + (LEAST(GREATEST(attempt_count, 1), 8) * INTERVAL '15 minutes')
      END
  WHERE user_id = target_user_id
  RETURNING * INTO request_row;

  IF request_row.user_id IS NULL THEN
    RETURN NULL;
  END IF;

  RETURN request_row;
END;
$$;

CREATE OR REPLACE FUNCTION public.mark_account_deletion_skipped_cancelled(
  target_user_id uuid
)
RETURNS public.account_deletion_requests
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  request_row public.account_deletion_requests;
BEGIN
  IF auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'Only service_role may mark account deletion skips.'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO request_row
  FROM public.account_deletion_requests
  WHERE user_id = target_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  IF request_row.app_data_deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Account app data has already been deleted; deletion cannot be skipped as cancelled.'
      USING ERRCODE = '55000';
  END IF;

  UPDATE public.account_deletion_requests
  SET status = 'cancelled',
      cancelled_at = COALESCE(cancelled_at, now()),
      processing_started_at = NULL,
      processing_worker_id = NULL,
      next_attempt_at = NULL
  WHERE user_id = target_user_id
    AND app_data_deleted_at IS NULL
  RETURNING * INTO request_row;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Account app data has already been deleted; deletion cannot be skipped as cancelled.'
      USING ERRCODE = '55000';
  END IF;

  RETURN request_row;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_account_deletion_health()
RETURNS TABLE (
  overdue_count bigint,
  repeated_failure_count bigint,
  stale_processing_count bigint,
  oldest_overdue_hours integer,
  max_attempt_count integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'Only service_role may read account deletion health.'
      USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT
    COUNT(*) FILTER (
      WHERE release_at <= now() - INTERVAL '48 hours'
    )::bigint AS overdue_count,
    COUNT(*) FILTER (
      WHERE status IN ('failed', 'processing')
        AND attempt_count >= 3
    )::bigint AS repeated_failure_count,
    COUNT(*) FILTER (
      WHERE status = 'processing'
        AND (
          processing_started_at IS NULL
          OR processing_started_at < now() - INTERVAL '1 hour'
        )
    )::bigint AS stale_processing_count,
    COALESCE(
      FLOOR(
        EXTRACT(
          EPOCH FROM (
            now() - MIN(release_at) FILTER (
              WHERE release_at <= now() - INTERVAL '48 hours'
            )
          )
        ) / 3600
      )::integer,
      0
    ) AS oldest_overdue_hours,
    COALESCE(
      MAX(attempt_count) FILTER (
        WHERE status IN ('failed', 'processing')
          AND attempt_count >= 3
      ),
      0
    )::integer AS max_attempt_count
  FROM public.account_deletion_requests
  WHERE cancelled_at IS NULL
    AND status IN ('pending', 'failed', 'processing');
END;
$$;

REVOKE ALL ON FUNCTION public.request_account_deletion(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.request_account_deletion(text) FROM anon;
REVOKE ALL ON FUNCTION public.request_account_deletion(text) FROM authenticated;
GRANT EXECUTE ON FUNCTION public.request_account_deletion(text) TO authenticated;

REVOKE ALL ON FUNCTION public.cancel_account_deletion() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.cancel_account_deletion() FROM anon;
REVOKE ALL ON FUNCTION public.cancel_account_deletion() FROM authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_account_deletion() TO authenticated;

REVOKE ALL ON FUNCTION public.claim_due_account_deletions(integer, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.claim_due_account_deletions(integer, text) FROM anon;
REVOKE ALL ON FUNCTION public.claim_due_account_deletions(integer, text) FROM authenticated;
GRANT EXECUTE ON FUNCTION public.claim_due_account_deletions(integer, text) TO service_role;

REVOKE ALL ON FUNCTION public.delete_account_app_data(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.delete_account_app_data(uuid) FROM anon;
REVOKE ALL ON FUNCTION public.delete_account_app_data(uuid) FROM authenticated;
GRANT EXECUTE ON FUNCTION public.delete_account_app_data(uuid) TO service_role;

REVOKE ALL ON FUNCTION public.mark_account_deletion_failed(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.mark_account_deletion_failed(uuid, text) FROM anon;
REVOKE ALL ON FUNCTION public.mark_account_deletion_failed(uuid, text) FROM authenticated;
GRANT EXECUTE ON FUNCTION public.mark_account_deletion_failed(uuid, text) TO service_role;

REVOKE ALL ON FUNCTION public.mark_account_deletion_skipped_cancelled(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.mark_account_deletion_skipped_cancelled(uuid) FROM anon;
REVOKE ALL ON FUNCTION public.mark_account_deletion_skipped_cancelled(uuid) FROM authenticated;
GRANT EXECUTE ON FUNCTION public.mark_account_deletion_skipped_cancelled(uuid) TO service_role;

REVOKE ALL ON FUNCTION public.get_account_deletion_health() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_account_deletion_health() FROM anon;
REVOKE ALL ON FUNCTION public.get_account_deletion_health() FROM authenticated;
GRANT EXECUTE ON FUNCTION public.get_account_deletion_health() TO service_role;

COMMENT ON COLUMN public.account_deletion_requests.app_data_deleted_at IS
  'Timestamp recorded in the same transaction as delete_account_app_data(). Once set, cancellation is permanently refused.';
COMMENT ON FUNCTION public.cancel_account_deletion() IS
  'Cancels the caller account deletion request only while pending or failed with app data still intact. Raises 55000 once processing starts or app data is deleted.';
COMMENT ON FUNCTION public.claim_due_account_deletions(integer, text) IS
  'Service-only worker claim function for due account deletions using row locking. Never abandons due rows after 10 attempts and orders by least-recently attempted first so failing rows cannot starve newer due requests.';
COMMENT ON FUNCTION public.delete_account_app_data(uuid) IS
  'Service-only deletion of Yidhan app rows for a user. Confirms under row lock that the request is processing and not cancelled, and records app_data_deleted_at in the same transaction.';
COMMENT ON FUNCTION public.get_account_deletion_health() IS
  'Service-only aggregate counts of overdue, repeatedly failing, and stale-processing account deletion requests. Returns no user identifiers or error text.';

COMMIT;
