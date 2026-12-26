-- Undo migration B: put the key fields back into user_metadata (item 136)
--
-- Not a migration. Run it only to go back to a web build from before #400, which reads
-- user_metadata. Design: docs/plans/2026-12-21-vault-table-design.md, "Interruption and rollback".
--
-- It copies each account's row from account_vaults, not the snapshot, so the passphrase and the
-- recovery key that work today keep working. Everything else in user_metadata stays.
--
-- It also works when migration B never ran and a vault has changed since migration A.
--
-- ORDER: run this, then deploy the old build. Until that is live, do not change a passphrase or
-- a recovery key and do not set up an account: that would go to the table only. If it happened,
-- run this again. A session keeps the marker for up to an hour, and until then an old client says
-- "Unlock failed" and writes nothing. Wait for it. Signing out and in is quicker, but on the web
-- it deletes the notes that were not sent yet.
--
-- It runs in one transaction. It stops with nothing changed when user_metadata holds a key that
-- it would destroy, and vault_copies_preflight.sql names the account. An account with no row is
-- left alone: an old client set it up, and it opens there.
--
-- The SQL editor may warn about a new table without row level security. It is temporary and is gone
-- when the file ends. Choose "Run without RLS". The other button adds a line that fails after the
-- change is saved.
--
-- A sign-in that was under way at that moment can put the marker back. If an account still says
-- "Unlock failed" after its token has refreshed, run this again.
--
-- account_vaults and schema_version stay. The snapshot is replaced with what this restores, so
-- migration B can run again. An old copy that was settled away (see the preflight) is then gone.
--
-- TO MOVE AGAIN: run vault_copies_preflight.sql and do what it says for each account that an old
-- client has written since, then run migration B. An account whose passphrase was changed on the old
-- web stops there, because the row has the one from before; that needs a look by hand.
-- NEVER drop the tables to start over, whatever the header of add_account_vaults.sql says: the
-- phones still keep their records in them.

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

-- No account changes between the checks and the write, and no client saves a row meanwhile.
LOCK TABLE auth.users IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.account_vaults IN SHARE ROW EXCLUSIVE MODE;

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
SELECT f.user_id, f.finding, (
  -- The six fields only. A row can hold a field from a later client, and it must not replace
  -- something else in user_metadata.
  SELECT jsonb_object_agg(field.key, field.value) FROM jsonb_each(f.row_data) AS field
  WHERE field.key = ANY (ARRAY[
      'encryption_salt', 'encryption_key_check', 'encryption_key_check_iv',
      'encryption_key_check_version', 'encryption_version', 'vault'])
) AS restored
FROM found f;

DO $$
DECLARE
  stopped integer;
BEGIN
  SELECT count(*) INTO stopped FROM pg_temp.vault_copies
  WHERE finding IN ('differs', 'second key', 'marker changed');
  IF stopped > 0 THEN
    RAISE EXCEPTION '% account(s) hold a key in user_metadata that this would destroy. Nothing was changed. Run vault_copies_preflight.sql: it names them.', stopped;
  END IF;
END;
$$;

UPDATE auth.users u
SET raw_user_meta_data =
  (CASE WHEN jsonb_typeof(u.raw_user_meta_data) = 'object' THEN u.raw_user_meta_data ELSE '{}' END
    - ARRAY[
      'encryption_salt', 'encryption_key_check', 'encryption_key_check_iv',
      'encryption_key_check_version', 'encryption_version', 'vault'])
  || c.restored
FROM pg_temp.vault_copies c
WHERE c.user_id = u.id AND c.finding IN ('old copy', 'marker', 'nothing there');

INSERT INTO public.account_vaults_snapshot (user_id, data)
SELECT c.user_id, c.restored FROM pg_temp.vault_copies c
WHERE c.finding IN ('old copy', 'marker', 'nothing there')
ON CONFLICT (user_id) DO UPDATE SET data = EXCLUDED.data, taken_at = now();

COMMIT;

-- `restored` and `rows` should match, and `markers_left` should be 0. A marker that is left
-- belongs to an account with no row. The preflight names it.
SELECT
  (SELECT count(*) FROM public.account_vaults) AS rows,
  (SELECT count(*) FROM auth.users u JOIN public.account_vaults v ON v.user_id = u.id
    WHERE u.raw_user_meta_data -> 'encryption_salt' = v.data -> 'encryption_salt') AS restored,
  (SELECT count(*) FROM auth.users WHERE raw_user_meta_data ->> 'encryption_salt' = 'moved') AS markers_left;
