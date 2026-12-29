-- Migration drift check
--
-- Run this in the Supabase SQL editor after deploying, and any time sync
-- entries block for a reason that looks environmental (42501, 23502, 23514).
--
-- Why this exists: `default_user_id_to_auth_uid.sql` shipped alongside a client
-- change that stopped sending `user_id` on inserts, but was never applied to
-- production. Updates to existing rows kept working, so nothing looked broken —
-- while every new note and tag silently failed RLS and blocked in the sync
-- queue. Migrations here are applied by hand, so nothing else catches that.
--
-- Every row should read 'applied'. Anything 'MISSING' means the client is
-- running ahead of the database.
--
-- Two rows can say 'waiting for ...' instead. That is a step that comes later by hand,
-- and nothing is wrong until then: no client needs it. They are in `later` below, apart
-- from the checks, so that MISSING always means a fault.

WITH checks(check_name, ok) AS (
  VALUES
    -- default_user_id_to_auth_uid.sql
    ('notes.user_id defaults to auth.uid()', EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notes'
        AND column_name = 'user_id' AND column_default LIKE '%auth.uid()%')),
    ('tags.user_id defaults to auth.uid()', EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'tags'
        AND column_name = 'user_id' AND column_default LIKE '%auth.uid()%')),
    ('note_shares.user_id defaults to auth.uid()', EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'note_shares'
        AND column_name = 'user_id' AND column_default LIKE '%auth.uid()%')),

    -- launch_security_hardening.sql
    ('notes E2EE-only constraint', EXISTS (
      SELECT 1 FROM pg_constraint WHERE conname = 'chk_notes_e2ee_only')),
    ('note_shares E2EE-only constraint', EXISTS (
      SELECT 1 FROM pg_constraint WHERE conname = 'chk_note_shares_e2ee_only')),
    ('fetch_shared_note RPC', EXISTS (
      SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'fetch_shared_note')),

    -- launch_security_hardening.sql owns the final note_shares policy set. It
    -- drops every pre-existing policy on the table, so the earlier names from
    -- fix_note_shares_rls_ownership.sql are gone on a correctly migrated
    -- database — check the hardened set, not the superseded one.
    ('note_shares hardened policy set', (
      SELECT count(*) = 4 FROM pg_policies WHERE schemaname = 'public'
        AND tablename = 'note_shares'
        AND policyname IN (
          'note_shares_select_own',
          'note_shares_insert_own_note',
          'note_shares_update_own_note',
          'note_shares_delete_own'))),
    ('no pre-hardening note_shares policies linger', NOT EXISTS (
      SELECT 1 FROM pg_policies WHERE schemaname = 'public'
        AND tablename = 'note_shares'
        AND policyname NOT LIKE 'note\_shares\_%')),

    -- add_notes_updated_at_trigger.sql
    ('notes updated_at trigger', EXISTS (
      SELECT 1 FROM pg_trigger WHERE tgname = 'notes_updated_at_trigger')),

    -- add_schema_version.sql
    --
    -- Existence only. A `SELECT ... FROM public.schema_version` here would fail at
    -- parse time on a database that has not had the migration applied — which is
    -- precisely when this script is run. The migration seeds its own row; read the
    -- level with `SELECT version FROM public.schema_version` once this reads applied.
    ('schema_version table', EXISTS (
      SELECT 1 FROM information_schema.tables
      WHERE table_schema = 'public' AND table_name = 'schema_version')),

    -- add_min_client_versions.sql
    -- Existence and constraints only, for the same parse-time reason as schema_version above.
    ('schema_version min client version columns', (
      SELECT count(*) = 3 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'schema_version'
        AND column_name IN ('min_web_version', 'min_ios_version', 'min_android_version')
        AND is_nullable = 'NO'
        AND data_type = 'integer')
      AND (
        SELECT count(*) = 3 FROM pg_constraint
        WHERE conrelid = to_regclass('public.schema_version')
          AND conname IN (
            'chk_schema_version_min_web',
            'chk_schema_version_min_ios',
            'chk_schema_version_min_android'))),

    -- disable_welcome_note_trigger.sql
    -- The obsolete server trigger inserted plaintext notes and would violate
    -- chk_notes_e2ee_only. Welcome notes are created encrypted on the client
    -- during passphrase setup. Both the trigger and its function must be absent.
    ('no obsolete on_auth_user_created trigger', NOT EXISTS (
      SELECT 1 FROM pg_trigger t
      JOIN pg_class c ON c.oid = t.tgrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'auth' AND c.relname = 'users'
        AND t.tgname = 'on_auth_user_created'
        AND NOT t.tgisinternal)),
    ('no obsolete create_welcome_note function', NOT EXISTS (
      SELECT 1 FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'create_welcome_note')),

    -- add_account_deletion_workflow.sql
    ('account_deletion_requests table', EXISTS (
      SELECT 1 FROM information_schema.tables
      WHERE table_schema = 'public' AND table_name = 'account_deletion_requests')),
    ('request_account_deletion RPC', EXISTS (
      SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'request_account_deletion')),

    -- harden_account_deletion_workflow.sql
    -- Uses to_regclass / to_regprocedure so running before the migration returns
    -- MISSING instead of failing at runtime.
    ('account_deletion_requests app_data_deleted_at column and guard', EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'account_deletion_requests'
        AND column_name = 'app_data_deleted_at')
      AND EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE connamespace = 'public'::regnamespace
          AND conrelid = to_regclass('public.account_deletion_requests')
          AND conname = 'account_deletion_requests_no_cancel_after_delete_check'
          AND convalidated = true)),
    ('get_account_deletion_health RPC (service_role only)', COALESCE(
      has_function_privilege('service_role', to_regprocedure('public.get_account_deletion_health()')::oid, 'EXECUTE')
      AND NOT has_function_privilege('authenticated', to_regprocedure('public.get_account_deletion_health()')::oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', to_regprocedure('public.get_account_deletion_health()')::oid, 'EXECUTE'),
      false)),

    -- add_account_vaults.sql
    -- Existence and access only, for the same reason as schema_version above. A NULL
    -- from has_*_privilege means the table is not there, so it counts as MISSING.
    ('account_vaults policy set, with RLS on', (
      SELECT count(*) = 3 FROM pg_policies WHERE schemaname = 'public'
        AND tablename = 'account_vaults'
        AND policyname IN (
          'account_vaults_select_own',
          'account_vaults_insert_own',
          'account_vaults_update_own'))
      AND EXISTS (
        SELECT 1 FROM pg_class
        WHERE oid = to_regclass('public.account_vaults') AND relrowsecurity)),
    ('account_vaults triggers', (
      SELECT count(*) = 2 FROM pg_trigger
      WHERE tgrelid = to_regclass('public.account_vaults') AND tgenabled = 'O'
        AND tgname IN ('account_vaults_before_insert', 'account_vaults_before_update'))),
    ('account_vaults cannot be read by anon or deleted by a client', COALESCE(
      NOT has_table_privilege('anon', to_regclass('public.account_vaults')::oid, 'SELECT')
      AND NOT has_table_privilege('authenticated', to_regclass('public.account_vaults')::oid, 'DELETE'),
      false)),

    -- enable_realtime_publication.sql
    -- A table outside the publication sends no live changes, and nothing errors:
    -- the client's socket opens and stays silent.
    ('notes in the supabase_realtime publication', EXISTS (
      SELECT 1 FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'notes')),
    ('tags in the supabase_realtime publication', EXISTS (
      SELECT 1 FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'tags')),
    ('note_tags in the supabase_realtime publication', EXISTS (
      SELECT 1 FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'note_tags'))
), later(check_name, ok, until_then) AS (
  VALUES
    -- remove_old_vault_copies.sql, migration B
    -- True when every account has either no key field in user_metadata, as a new sign-up
    -- has, or exactly the marker. It turns back to waiting if a sign-in that ran at the
    -- same moment wrote an old copy back; running migration B again settles that.
    ('old vault copies removed from user_metadata', NOT EXISTS (
      SELECT 1 FROM auth.users
      WHERE (raw_user_meta_data ->> 'encryption_salt' IS NOT NULL
             OR raw_user_meta_data ->> 'vault' IS NOT NULL)
        AND NOT COALESCE(
          raw_user_meta_data ->> 'encryption_salt' = 'moved'
          AND raw_user_meta_data -> 'vault' = '{"version": 2}'
          AND raw_user_meta_data ->> 'encryption_key_check' IS NULL
          AND raw_user_meta_data ->> 'encryption_key_check_iv' IS NULL
          AND raw_user_meta_data ->> 'encryption_key_check_version' IS NULL
          AND raw_user_meta_data ->> 'encryption_version' IS NULL, false)),
      'waiting for migration B'),
    ('snapshot of the old vault copies dropped', to_regclass('public.account_vaults_snapshot') IS NULL,
      'waiting for a week after migration B')
)
SELECT check_name, status FROM (
  SELECT check_name, CASE WHEN ok THEN 'applied' ELSE 'MISSING' END AS status FROM checks
  UNION ALL
  SELECT check_name, CASE WHEN ok THEN 'applied' ELSE until_then END FROM later
) AS result
ORDER BY status = 'applied', status <> 'MISSING', check_name;
