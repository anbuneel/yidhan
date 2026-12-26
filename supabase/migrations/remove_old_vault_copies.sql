-- Remove the old copy of the vault from user_metadata (item 136, migration B)
--
-- Design: docs/plans/2026-12-21-vault-table-design.md
--
-- Migration A copied every account's key fields from auth.users.raw_user_meta_data to
-- account_vaults, and every client on main reads them there. This replaces the old copy with a
-- fixed marker: encryption_salt "moved" and vault {"version": 2}. The marker keeps a client from
-- before the table from taking the account for a new one and making it a second key.
--
-- Everything else in user_metadata stays, such as the display name. No row in account_vaults and
-- no note is touched.
--
-- BEFORE running it:
--   1. Every open web tab is reloaded, and every phone has a build that reads the table.
--   2. No browser test runs on code from before #400: it would write the old place again.
--   3. Run ../vault_copies_preflight.sql. `stops_migration_b` must be false on every line.
--
-- It runs in one transaction. If any account's old copy is not what migration A copied, or an
-- account has a key and no row, it stops with nothing changed, and the preflight names the
-- account. It can be run again: an account that has the marker is left as it is.
--
-- The SQL editor may warn about a new table without row level security. It is temporary and is gone
-- when the file ends. Choose "Run without RLS". The other button adds a line that fails after the
-- change is saved.
--
-- AFTER it, run verify_migration_state.sql. If a sign-in was under way at that moment, the auth
-- server may have written back what it had read: "old vault copies removed" then says
-- "waiting for migration B", and running this file again settles it.
--
-- schema_version stays at 2. Clients refuse to write when the database is behind the version
-- they need, and no client needs this migration: with the old copy or the marker they read the
-- same row. Raising it would not stop an old client either, because that needs only 1.
--
-- TO UNDO: ../undo_remove_old_vault_copies.sql.
--
-- LATER, by hand, about a week after this ran, once every device has unlocked since and the
-- preflight says "marker" or "not set up" for every account. After it there is no undo script:
--
--   DROP TABLE public.account_vaults_snapshot;

BEGIN;

-- A sign-in or a sign-up holds its lock for an instant. If something holds one for longer, stop
-- rather than keep everyone waiting: run the file again.
SET LOCAL lock_timeout = '10s';
-- auth.users has row level security. A role it applies to would see no accounts and change
-- nothing, in silence. With this it gets an error.
SET LOCAL row_security = off;

DO $$
BEGIN
  IF to_regclass('public.account_vaults') IS NULL THEN
    RAISE EXCEPTION 'account_vaults does not exist. Migration A (add_account_vaults.sql) has not run. Nothing was changed.';
  END IF;
  IF to_regclass('public.account_vaults_snapshot') IS NULL THEN
    RAISE EXCEPTION 'account_vaults_snapshot was dropped, so there is nothing to compare with. Nothing was changed.';
  END IF;
END;
$$;

-- No account can be added, changed or deleted between the checks and the write.
LOCK TABLE auth.users IN SHARE ROW EXCLUSIVE MODE;

CREATE TEMP TABLE vault_copies ON COMMIT DROP AS
-- The next lines, to "end of the shared part", are the same in vault_copies_preflight.sql,
-- migrations/remove_old_vault_copies.sql and undo_remove_old_vault_copies.sql. A test compares
-- them.
WITH old_copy AS (
  -- The key fields in user_metadata. A JSON null counts as missing, as it does in every client.
  -- The auth server can store the whole column as a JSON null.
  SELECT u.id AS user_id, COALESCE((
    SELECT jsonb_object_agg(field.key, field.value)
    FROM jsonb_each(CASE WHEN jsonb_typeof(u.raw_user_meta_data) = 'object'
                         THEN u.raw_user_meta_data ELSE '{}' END) AS field
    WHERE field.key IN (
      'encryption_salt', 'encryption_key_check', 'encryption_key_check_iv',
      'encryption_key_check_version', 'encryption_version', 'vault')
      AND jsonb_typeof(field.value) <> 'null'
  ), '{}') AS fields
  FROM auth.users u
), compared AS (
  SELECT o.user_id, o.fields, v.data AS row_data, v.revision, s.data IS NOT NULL AS in_snapshot,
    COALESCE((
      SELECT jsonb_object_agg(field.key, field.value) FROM jsonb_each(s.data) AS field
      WHERE jsonb_typeof(field.value) <> 'null'
    ), '{}') AS snapshot
  FROM old_copy o
  LEFT JOIN public.account_vaults v ON v.user_id = o.user_id
  LEFT JOIN public.account_vaults_snapshot s ON s.user_id = o.user_id
), found AS (
  SELECT c.*, CASE
    WHEN row_data IS NULL AND fields = '{}' AND NOT in_snapshot THEN 'not set up'
    WHEN row_data IS NULL AND (in_snapshot
      OR (jsonb_typeof(fields -> 'encryption_salt') = 'string'
          AND fields ->> 'encryption_salt' NOT IN ('', 'moved'))) THEN 'no row'
    WHEN row_data IS NULL THEN 'no usable key'
    WHEN fields = '{"encryption_salt": "moved", "vault": {"version": 2}}' THEN 'marker'
    WHEN fields = '{}' THEN 'nothing there'
    WHEN in_snapshot AND fields = snapshot THEN 'old copy'
    WHEN fields ->> 'encryption_salt' = 'moved' THEN 'marker changed'
    -- The salt never changes after a setup, so the same salt as the row means the same key.
    WHEN fields -> 'encryption_salt' = row_data -> 'encryption_salt' THEN 'differs'
    ELSE 'second key'
  END AS finding
  FROM compared c
)
-- end of the shared part
SELECT user_id, finding FROM found;

DO $$
DECLARE
  stopped integer;
BEGIN
  SELECT count(*) INTO stopped FROM pg_temp.vault_copies
  WHERE finding NOT IN ('old copy', 'marker', 'nothing there', 'not set up');
  IF stopped > 0 THEN
    RAISE EXCEPTION '% account(s) need a look first. Nothing was changed. Run vault_copies_preflight.sql: it names them and says what to do.', stopped;
  END IF;
END;
$$;

UPDATE auth.users u
SET raw_user_meta_data =
  (CASE WHEN jsonb_typeof(u.raw_user_meta_data) = 'object' THEN u.raw_user_meta_data ELSE '{}' END
    - ARRAY[
      'encryption_salt', 'encryption_key_check', 'encryption_key_check_iv',
      'encryption_key_check_version', 'encryption_version', 'vault'])
  || '{"encryption_salt": "moved", "vault": {"version": 2}}'
FROM pg_temp.vault_copies c
WHERE c.user_id = u.id AND c.finding IN ('old copy', 'nothing there');

COMMIT;

-- `rows` and `markers` should match, and `old_copies` should be 0.
SELECT
  (SELECT count(*) FROM public.account_vaults) AS rows,
  (SELECT count(*) FROM auth.users WHERE raw_user_meta_data ->> 'encryption_salt' = 'moved') AS markers,
  (SELECT count(*) FROM auth.users WHERE raw_user_meta_data ->> 'encryption_salt' <> 'moved') AS old_copies;
